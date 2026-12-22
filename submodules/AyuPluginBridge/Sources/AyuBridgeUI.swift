import Foundation
import QuartzCore
import UIKit

/// Every UIKit object is confined to main. Worker submits JSON commands only.
/// One main-queue drain coalesces all queued mutations; reads flush earlier mutations.
final class AyuBridgeUI: @unchecked Sendable {
    /// Telegram's image view: an `ImageView` to the host; its avatar and round-corner members are the SDK's.
    static let backupImageViewClass = "org.telegram.ui.Components.BackupImageView"
    private struct ViewMetadata {
        let owner: String
        let generation: UUID
        let className: String
        /// Of an `EditText`, as the commands queued so far leave it.
        var lineMode = AyuBridgeInputLineMode.unspecified
    }

    struct Command: Sendable {
        let owner: String
        let generation: UUID
        let handle: String
        let method: String
        let arguments: [AyuBridgeValue]
        let backgroundDrawableHandle: String?
        let layoutClassName: String?
        let layoutHandle: String?
        let animationCompletionCallbackID: String?

        init(owner: String, generation: UUID, handle: String, method: String,
             arguments: [AyuBridgeValue], backgroundDrawableHandle: String?,
             layoutClassName: String?, layoutHandle: String?,
             animationCompletionCallbackID: String? = nil) {
            self.owner = owner
            self.generation = generation
            self.handle = handle
            self.method = method
            self.arguments = arguments
            self.backgroundDrawableHandle = backgroundDrawableHandle
            self.layoutClassName = layoutClassName
            self.layoutHandle = layoutHandle
            self.animationCompletionCallbackID = animationCompletionCallbackID
        }
    }
    typealias Callback = @Sendable (String, UUID, String, [AyuBridgeValue]) -> Void
    /// A callback whose last argument runs once the plugin has finished it, or once it is known never to run.
    typealias TrackedCallback = @Sendable (String, UUID, String, [AyuBridgeValue], @escaping @Sendable () -> Void) -> Void
    /// Nil delivers touch MOVE events without the bound of `AyuBridgeTouch`.
    private let trackedCallback: TrackedCallback?
    private let lock = NSLock()
    private var pending: [Command] = []
    private var scheduled = false
    private let limit: Int
    private let byteLimit: Int
    private var pendingBytes = 0
    private let callback: Callback
    // Main-only state; not exposed to worker or plugin code.
    private var views: [String: AyuBridgeView] = [:]
    // Protected by `lock`; enqueue validates type-specific operations off-main.
    private var viewMetadata: [String: ViewMetadata] = [:]
    private var containers: [String: UIView] = [:]
    private var mountedRoots: [String: Set<String>] = [:]
    private var generations: [String: UUID] = [:]
    private var customDialogs: [String: any AyuBridgeModal] = [:]
    private var propertyAnimators: [String: UIViewPropertyAnimator] = [:]

    init(limit: Int, byteLimit: Int, callback: @escaping Callback, tracked: TrackedCallback? = nil) {
        self.limit = limit
        self.byteLimit = byteLimit
        self.callback = callback
        self.trackedCallback = tracked
    }

    @MainActor func install(owner: String, generation: UUID, container: UIView?) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.remove(owner: owner)
        self.generations[owner] = generation
        self.containers[owner] = container
        self.lock.lock()
        self.viewMetadata = self.viewMetadata.filter { $0.value.owner != owner }
        self.lock.unlock()
    }

    @MainActor func setContainer(owner: String, container: UIView?) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.containers[owner] = container
        for handle in self.mountedRoots[owner] ?? [] {
            guard let view = self.views[handle], view.owner == owner else { continue }
            if let container {
                container.addSubview(view)
                view.frame = container.bounds
                view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                view.setNeedsLayout()
            } else {
                // Preserve child hierarchy while the preview's surface is detached.
                view.removeFromSuperview()
            }
        }
    }

    @MainActor func remove(owner: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        let handles = self.views.compactMap { $0.value.owner == owner ? $0.key : nil }
        for handle in handles {
            if let view = self.views.removeValue(forKey: handle) {
                self.stopAnimator(for: handle, view: view, preservingCurrent: false)
                view.layer.removeAllAnimations(); view.callback = nil; view.trackedCallback = nil; view.textWatcherCallback = nil
                view.clearTextWatchers(); view.removeFromSuperview()
            }
        }
        AyuBridgeWebView.tearDown(owner: owner)
        if let generation = self.generations[owner] { AyuBridgeWindows.tearDown(generation: generation) }
        self.containers.removeValue(forKey: owner)
        self.mountedRoots.removeValue(forKey: owner)
        self.generations.removeValue(forKey: owner)
        self.customDialogs.removeValue(forKey: owner)?.dismiss(animated: false)
        self.lock.lock()
        self.viewMetadata = self.viewMetadata.filter { $0.value.owner != owner }
        self.pending.removeAll { $0.owner == owner }
        self.pendingBytes = self.pending.reduce(0) { total, command in
            total + ((try? JSONEncoder().encode(command.arguments).count) ?? 0) + 256
        }
        self.lock.unlock()
    }

    @MainActor func create(owner: String, generation: UUID, handle: String, className: String,
                           isIndeterminateProgressBar: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard self.generations[owner] == generation else { return }
        let view = AyuBridgeView(owner: owner, className: className,
                                 isIndeterminateProgressBar: isIndeterminateProgressBar)
        view.callback = { [callback = self.callback] callbackID, arguments in
            // This closure enqueues work; it never enters Python or waits on its queue.
            callback(owner, generation, callbackID, [.object(["$handle": .string(handle), "$class": .string(className)])] + arguments)
        }
        view.scrollChanged = { [weak self] scrolled in self?.noteScroll(of: scrolled) }
        view.textWatcherCallback = { [callback = self.callback] callbackID, arguments in
            // The watched view closes the arguments: the SDK binds the watcher's `Editable` to it and does not pass it on.
            callback(owner, generation, callbackID, arguments + [.object(["$handle": .string(handle), "$class": .string(className)])])
        }
        if let tracked = self.trackedCallback {
            view.trackedCallback = { callbackID, arguments, completed in
                tracked(owner, generation, callbackID, [.object(["$handle": .string(handle), "$class": .string(className)])] + arguments, completed)
            }
        }
        self.views[handle] = view
        self.lock.lock()
        self.viewMetadata[handle] = ViewMetadata(owner: owner, generation: generation, className: className)
        self.lock.unlock()
    }

    func enqueue(_ commands: [Command]) throws {
        let bytes = try commands.reduce(0) { total, command in total + (try JSONEncoder().encode(command.arguments).count) + 256 }
        self.lock.lock()
        do {
            for command in commands { try self.validateTextCommand(command) }
        } catch {
            self.lock.unlock()
            throw error
        }
        guard commands.count <= self.limit - self.pending.count, bytes <= self.byteLimit - self.pendingBytes else {
            self.lock.unlock()
            throw AyuBridgeFailure("resource_limit", "Too many pending UI commands")
        }
        self.pending.append(contentsOf: commands)
        self.pendingBytes += bytes
        let needsSchedule = !self.scheduled
        self.scheduled = true
        self.lock.unlock()
        if needsSchedule { DispatchQueue.main.async { [self] in self.flush() } }
    }

    @MainActor func flush() {
        dispatchPrecondition(condition: .onQueue(.main))
        self.lock.lock()
        let commands = self.pending
        self.pending.removeAll(keepingCapacity: true)
        self.pendingBytes = 0
        self.scheduled = false
        self.lock.unlock()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for command in commands {
            guard self.generations[command.owner] == command.generation,
                  let view = self.views[command.handle], view.owner == command.owner else { continue }
            self.apply(command, to: view)
        }
        CATransaction.commit()
    }

    @MainActor func read(owner: String, handle: String, method: String) throws -> AyuBridgeValue {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard let view = self.views[handle], view.owner == owner else {
            throw AyuBridgeFailure("invalid_handle", "View is unavailable")
        }
        view.layoutBridgeHierarchy()
        switch method {
        case "getMeasuredWidth", "getMeasuredHeight":
            let size = view.bridgeMeasured.flatMap { $0.bounds == view.bounds.size ? $0.size : nil } ?? view.bounds.size
            return .integer(Int64((method == "getMeasuredWidth" ? size.width : size.height).rounded()))
        case "getWidth": return .integer(Int64(view.bounds.width.rounded()))
        case "getHeight": return .integer(Int64(view.bounds.height.rounded()))
        case "getX": return .number(Double(view.frame.minX))
        case "getLocationOnScreen", "getLocationInWindow":
            // Android reports pixels; this bridge's density is 1. A detached hierarchy is measured from its root.
            var root: UIView = view
            while let parent = root.superview { root = parent }
            var point = view.convert(view.bounds.origin, to: root)
            if method == "getLocationOnScreen", let window = root as? UIWindow { point = window.convert(point, to: window.screen.coordinateSpace) }
            return .array([.integer(Int64(point.x.rounded())), .integer(Int64(point.y.rounded()))])
        case "getY": return .number(Double(view.frame.minY))
        case "getId": return .integer(Int64(view.bridgeID))
        case "getMinimumWidth": return .integer(Int64(view.bridgeMinimumWidth))
        case "getMinimumHeight": return .integer(Int64(view.bridgeMinimumHeight))
        case "getElevation": return .number(Double(view.bridgeElevation))
         case "getAlpha": return .number(Double(view.alpha))
         case "getRotation": return .number(Double(view.bridgeRotation))
         case "getRotationX": return .number(Double(view.bridgeRotationX))
         case "getRotationY": return .number(Double(view.bridgeRotationY))
         case "getPivotX": return .number(Double(view.effectivePivot.x))
         case "getPivotY": return .number(Double(view.effectivePivot.y))
         case "getCameraDistance": return .number(Double(view.cameraDistance))
         case "getScaleX": return .number(Double(view.scaleX))
        case "getScaleY": return .number(Double(view.scaleY))
        case "getTranslationX": return .number(Double(view.translationX))
        case "getTranslationY": return .number(Double(view.translationY))
        case "getVisibility": return .integer(Int64(view.visibility))
        case "getOrientation": return .integer(Int64(view.orientation))
        case "getGravity": return .integer(view.gravity.rawValue)
        case "getClipChildren": return .bool(view.bridgeClipChildren)
        case "getClipToOutline": return .bool(view.bridgeClipToOutline)
        case "getScrollX": return .integer(view.scrollPosition.x)
        case "getScrollY": return .integer(view.scrollPosition.y)
        case "isFillViewport": return .bool(view.scrollFillViewport)
        case "isEnabled": return .bool(view.bridgeEnabled)
        case "isClickable": return .bool(view.bridgeClickable)
        case "isFocusable": return .bool(view.bridgeFocusable)
        case "isFocusableInTouchMode": return .bool(view.bridgeFocusableInTouchMode)
        case "getAdjustViewBounds": return .bool(view.bridgeAdjustViewBounds)
        case "isSelected": return .bool(view.bridgeSelected)
        case "isChecked": return .bool(view.bridgeChecked)
        case "isShown": return .bool(Self.isShown(view))
        case "hasFocus": return .bool(view.textInput?.isFirstResponder ?? false)
        case "getSelectionStart": return .integer(Int64(self.selectionOffset(view.textInput, isEnd: false)))
        case "getSelectionEnd": return .integer(Int64(self.selectionOffset(view.textInput, isEnd: true)))
        case "isAttachedToWindow": return .bool(view.window != nil)
        case "getText": return .string(view.label == nil ? "" : view.bridgeText)
        case "getTextSize":
            // Android answers pixels: points here (`AyuBridgeDisplayUnits`), with the font scale of an sp size applied.
            let font = view.checkBoxButton?.titleLabel?.font ?? view.label?.font ?? view.textView?.font ?? view.textField?.font
            guard let font else { throw AyuBridgeFailure.unsupported(method) }
            return .number(Double(font.pointSize))
        case "getContentDescription": return view.contentDescription.map(AyuBridgeValue.string) ?? .null
        case "getPaddingLeft": return .integer(Int64(view.padding.left.rounded()))
        case "getPaddingTop": return .integer(Int64(view.padding.top.rounded()))
        case "getPaddingRight": return .integer(Int64(view.padding.right.rounded()))
        case "getPaddingBottom": return .integer(Int64(view.padding.bottom.rounded()))
        case "getChildCount": return .integer(Int64(view.bridgeChildren.count))
        default: throw AyuBridgeFailure.unsupported(method)
        }
    }

    @MainActor private func selectionOffset(_ field: (UIView & UITextInput)?, isEnd: Bool) -> Int {
        guard let field, let selectedRange = field.selectedTextRange else { return -1 }
        let position = isEnd ? selectedRange.end : selectedRange.start
        return field.offset(from: field.beginningOfDocument, to: position)
    }

    @MainActor func setSelection(owner: String, handle: String, offset: Int) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard let view = self.views[handle], view.owner == owner, let field = view.textInput else {
            throw AyuBridgeFailure.unsupported("EditText.setSelection")
        }
        guard offset >= 0, offset <= view.inputText.utf16.count,
              let position = field.position(from: field.beginningOfDocument, offset: offset),
              let range = field.textRange(from: position, to: position) else {
            throw AyuBridgeFailure("invalid_arguments", "EditText selection is out of range")
        }
        field.selectedTextRange = range
    }

    /// The command router accepts these operations for both text classes, but an
    /// `EditText` takes line counts only once it is multi-line, and a multi-line one
    /// does not go back to a single-line field.
    /// Validate before queueing so unsupported cases fail synchronously.
    private func validateTextCommand(_ command: Command) throws {
        if command.method == "setText", command.arguments.first?.string?.contains(where: \.isNewline) == true {
            // `setTextValue` makes a field nobody made single-line multi-line for a text with line breaks.
            if var metadata = self.viewMetadata[command.handle], AyuBridgeView.isEditTextClass(metadata.className), metadata.lineMode == .unspecified {
                metadata.lineMode = .multiple
                self.viewMetadata[command.handle] = metadata
            }
            return
        }
        guard ["setSingleLine", "setMinLines", "setMaxLines", "setInputType"].contains(command.method) else { return }
        guard var metadata = self.viewMetadata[command.handle], metadata.owner == command.owner,
              metadata.generation == command.generation else {
            throw AyuBridgeFailure("invalid_handle", "View is unavailable")
        }
        var supportsMultiline = metadata.className == "android.widget.TextView" || metadata.className == AyuBridgeButtonDefaults.className
        if AyuBridgeView.isEditTextClass(metadata.className) {
            if let mode = AyuBridgeInputLineMode.after(command.method, command.arguments, current: metadata.lineMode) {
                guard metadata.lineMode != .multiple || mode == .multiple else {
                    throw AyuBridgeFailure.unsupported("A multi-line EditText made single-line")
                }
                metadata.lineMode = mode
                self.viewMetadata[command.handle] = metadata
            }
            supportsMultiline = metadata.lineMode == .multiple
        }
        guard command.method != "setInputType" else { return }
        guard supportsMultiline || AyuBridgeView.isEditTextClass(metadata.className) else {
            throw AyuBridgeFailure.unsupported(command.method)
        }
        guard let value = command.arguments.first else {
            throw AyuBridgeFailure("invalid_arguments", "Missing text layout value")
        }
        if !supportsMultiline, let lines = value.integer {
            // A single-line field shows one line whatever its maximum is, and has one line at least.
            if command.method == "setMaxLines", (1...64).contains(lines) { return }
            if command.method == "setMinLines", (0...1).contains(lines) { return }
        }
        var options = AyuBridgeTextLayoutOptions()
        if command.method == "setSingleLine" {
            try options.setSingleLine(value, supportsMultiline: supportsMultiline)
        } else if command.method == "setMinLines" {
            try options.setMinimumLines(value, supportsMultiline: supportsMultiline)
        } else {
            try options.setMaximumLines(value, supportsMultiline: supportsMultiline)
        }
    }

    struct DialogAction: Sendable {
        let title: String
        /// 0 = default, 1 = cancel, 2 = destructive.
        let style: Int
        let handler: @Sendable () -> Void
    }

    @MainActor func makeCustomDialog(owner: String, generation: UUID, handle: String, title: String?, message: String?, actions: [DialogAction], cancelable: Bool, fullscreen: Bool = false) throws -> AyuBridgeDialogViewController {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard self.generations[owner] == generation, let view = self.views[handle], view.owner == owner else {
            throw AyuBridgeFailure("invalid_handle", "Dialog content view is unavailable")
        }
        guard view.superview == nil else { throw AyuBridgeFailure("invalid_state", "Dialog content must not have a parent") }
        return AyuBridgeDialogViewController(title: title, message: message, content: view, actions: actions, cancelable: cancelable, fullscreen: fullscreen)
    }

    @MainActor func trackCustomDialog(owner: String, controller: any AyuBridgeModal) {
        self.customDialogs[owner] = controller
    }

    @MainActor func hasVisibleCustomDialog(owner: String) -> Bool {
        // A sheet that is sliding away no longer takes bulletins: they belong to the screen below.
        guard let dialog = self.customDialogs[owner], !dialog.isLeaving else { return false }
        return dialog.presentingViewController != nil
    }

    @MainActor func showDialogBulletin(owner: String, text: String, style: String) {
        guard let controller = self.customDialogs[owner], controller.presentingViewController != nil else { return }
        controller.showBulletin(text: text, style: style)
    }

    /// The view of a handle after every queued command was applied, for members that answer from main.
    /// `View.measure`: the size the layout engine gives the subtree under two measure specs
    /// (mode in the two top bits: 0 unspecified, 1 exactly, 2 at most).
    @MainActor func measure(owner: String, handle: String, widthSpec: Int32, heightSpec: Int32) throws {
        let view = try self.currentView(owner: owner, handle: handle)
        func part(_ spec: Int32) -> (mode: UInt32, size: CGFloat) {
            let bits = UInt32(bitPattern: spec)
            return (bits >> 30, CGFloat(bits & 0x3FFF_FFFF))
        }
        let width = part(widthSpec), height = part(heightSpec)
        guard width.mode < 3, height.mode < 3 else { throw AyuBridgeFailure("invalid_arguments", "Invalid measure spec") }
        // The layout engine reads 0 as no limit.
        let fit = view.sizeThatFits(CGSize(width: width.mode == 0 ? 0 : width.size, height: height.mode == 0 ? 0 : height.size))
        func resolved(_ part: (mode: UInt32, size: CGFloat), _ fit: CGFloat) -> CGFloat {
            part.mode == 1 ? part.size : part.mode == 2 ? min(fit, part.size) : fit
        }
        view.bridgeMeasured = (CGSize(width: resolved(width, fit.width), height: resolved(height, fit.height)), view.bounds.size)
    }

    @MainActor func currentView(owner: String, handle: String, generation: UUID? = nil) throws -> AyuBridgeView {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard generation == nil || self.generations[owner] == generation, let view = self.views[handle], view.owner == owner else {
            throw AyuBridgeFailure("invalid_handle", "View is unavailable")
        }
        return view
    }

    @MainActor func readText(owner: String, handle: String) throws -> String {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard let view = self.views[handle], view.owner == owner, view.textInput != nil else {
            throw AyuBridgeFailure("invalid_handle", "Text field is unavailable")
        }
        return view.inputText
    }

    @MainActor func replaceText(owner: String, handle: String, start: Int?, end: Int?, text: String, depth: Int) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard let view = self.views[handle], view.owner == owner, view.textInput != nil else {
            throw AyuBridgeFailure("invalid_handle", "Text field is unavailable")
        }
        try view.replaceInputText(start: start, end: end, with: text, depth: depth)
    }

    @MainActor private func field(owner: String, handle: String) throws -> AyuBridgeView {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard let view = self.views[handle], view.owner == owner, view.textInput != nil else {
            throw AyuBridgeFailure("invalid_handle", "Text field is unavailable")
        }
        return view
    }

    // MARK: ViewTreeObserver scroll listeners

    /// The callback of the scroll listeners registered through one view, by that view's handle.
    private var scrollWatchers: [String: String] = [:]
    private var scrolledRoots: [ObjectIdentifier: AyuBridgeView] = [:]

    @MainActor func setScrollWatcher(owner: String, handle: String, callback: String?) throws {
        _ = try self.currentView(owner: owner, handle: handle)
        self.scrollWatchers[handle] = callback
    }

    @MainActor private static func treeRoot(of view: AyuBridgeView) -> AyuBridgeView {
        var root = view, node = view.superview
        while let current = node {
            if let bridge = current as? AyuBridgeView { root = bridge }
            node = current.superview
        }
        return root
    }

    /// Something in a view tree scrolled. The listeners of that tree hear it once per turn of the main run loop,
    /// however many offsets changed in it, and nothing is sent while nobody listens.
    @MainActor private func noteScroll(of view: AyuBridgeView) {
        guard !self.scrollWatchers.isEmpty else { return }
        let root = Self.treeRoot(of: view)
        let scheduled = !self.scrolledRoots.isEmpty
        self.scrolledRoots[ObjectIdentifier(root)] = root
        guard !scheduled else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let roots = self.scrolledRoots
            self.scrolledRoots = [:]
            for (handle, callback) in self.scrollWatchers.sorted(by: { $0.key < $1.key }) {
                guard let anchor = self.views[handle] else { self.scrollWatchers[handle] = nil; continue }
                if roots[ObjectIdentifier(Self.treeRoot(of: anchor))] != nil { anchor.callback?(callback, []) }
            }
        }
    }

    /// `TextView.setKeyListener`: without one a field takes no typing and stays selectable. Answers whether it has one.
    @MainActor func keyListener(owner: String, handle: String, set editable: Bool?) throws -> Bool {
        let view = try self.field(owner: owner, handle: handle)
        if let editable { view.bridgeReadOnly = !editable; view.applyReadOnly() }
        return !view.bridgeReadOnly
    }

    @MainActor func setEditFilter(owner: String, handle: String, callback: String?) throws {
        try self.field(owner: owner, handle: handle).setEditFilter(callback: callback)
    }

    @MainActor func commitEdit(owner: String, handle: String, sequence: Int, text: String?) throws -> Bool {
        try self.field(owner: owner, handle: handle).commitHeldEdit(sequence: sequence, text: text)
    }

    @MainActor func requestFocus(owner: String, handle: String) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard let view = self.views[handle], view.owner == owner, view.bridgeEnabled, view.takesFocus,
              !view.isHidden, let field = view.textInput, view.inputEnabled, field.window != nil else { return false }
        return field.becomeFirstResponder()
    }

    /// `ViewGroup.requestFocus()` in touch mode (`FOCUS_BEFORE_DESCENDANTS`): a container made focusable in touch
    /// mode takes the focus itself, which the field that had it loses with its keyboard; any other offers it to
    /// its descendants in order and answers false when none takes it.
    @MainActor func requestFocusInDescendants(owner: String, handle: String) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard let root = self.views[handle], root.owner == owner, root.bridgeEnabled, !root.isHidden else { return false }
        if root.takesFocus {
            root.window?.endEditing(true)
            return true
        }
        func offer(_ parent: UIView) -> Bool {
            for child in parent.subviews where !child.isHidden {
                if let view = child as? AyuBridgeView, let field = view.textInput {
                    if view.owner == owner, view.bridgeEnabled, view.takesFocus, view.inputEnabled, field.window != nil, field.becomeFirstResponder() { return true }
                } else if offer(child) { return true }
            }
            return false
        }
        return offer(root)
    }

    @MainActor func mount(owner: String, handle: String) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard let container = self.containers[owner], let view = self.views[handle], view.owner == owner else {
            throw AyuBridgeFailure("no_container", "App has not attached a mount container for this plugin")
        }
        guard view.superview == nil || view.superview === container else {
            throw AyuBridgeFailure("invalid_state", "Remove view from its parent before mounting")
        }
        container.addSubview(view)
        self.mountedRoots[owner, default: []].insert(handle)
        // Parent owns the root's frame. It follows this explicit mount container only.
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.setNeedsLayout()
    }

    @MainActor func release(owner: String, handle: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        guard self.views[handle]?.owner == owner else { return }
        if let view = self.views[handle] {
            self.stopAnimator(for: handle, view: view, preservingCurrent: false)
        }
        self.mountedRoots[owner]?.remove(handle)
        if let view = self.views.removeValue(forKey: handle) {
            view.callback = nil; view.trackedCallback = nil; view.textWatcherCallback = nil; view.clearTextWatchers(); view.removeFromSuperview()
            view.web?.destroy()
        }
        self.lock.lock()
        if self.viewMetadata[handle]?.owner == owner { self.viewMetadata.removeValue(forKey: handle) }
        self.lock.unlock()
    }

    /// The views of objects nothing holds any more (`objects.sync`), in one hop to main: none of them is
    /// under a view that stays, so the trees they form leave together and are deallocated here.
    @MainActor func release(owner: String, handles: [String]) {
        dispatchPrecondition(condition: .onQueue(.main))
        self.flush()
        var removed: [AyuBridgeView] = []
        for handle in handles {
            guard let view = self.views[handle], view.owner == owner else { continue }
            self.stopAnimator(for: handle, view: view, preservingCurrent: false)
            self.mountedRoots[owner]?.remove(handle)
            self.views.removeValue(forKey: handle)
            view.callback = nil; view.trackedCallback = nil; view.textWatcherCallback = nil; view.clearTextWatchers()
            view.web?.destroy()
            removed.append(view)
        }
        // Detached from the outside in, a tree is taken apart without relayout of views that leave too.
        for view in removed where view.superview != nil { view.removeFromSuperview() }
        self.lock.lock()
        for handle in handles where self.viewMetadata[handle]?.owner == owner { self.viewMetadata.removeValue(forKey: handle) }
        self.lock.unlock()
    }

    /// How many views of `owner` exist on main; tests compare it with the host's object table.
    @MainActor func viewCount(owner: String) -> Int {
        self.views.values.reduce(0) { $0 + ($1.owner == owner ? 1 : 0) }
    }

    /// Stop a native animator without allowing a stale completion to reach the
    /// callback queue. When preservingCurrent is true, the presentation layer
    /// is copied back to the model before its animations are removed. This is
    /// deliberately a one-time snapshot, not a display-link/frame callback.
    @MainActor private func stopAnimator(for handle: String, view: AyuBridgeView, preservingCurrent: Bool) {
        let presentation = preservingCurrent ? view.layer.presentation() : nil
        let animator = self.propertyAnimators.removeValue(forKey: handle)

        if let animator {
            if preservingCurrent {
                if animator.state == .active {
                    animator.stopAnimation(false)
                    animator.finishAnimation(at: .current)
                }
            } else if animator.state == .active {
                animator.stopAnimation(true)
            }
        }

        if preservingCurrent {
            // The presentation layer can be absent before a delayed animator
            // has produced its first frame. In that case read the model only
            // after finishing at the current animator position, not before it
            // has been stopped (when it may already contain the target value).
            let currentAlpha = presentation.map { CGFloat($0.opacity) } ?? view.alpha
            let currentTransform = presentation?.transform ?? view.layer.transform
            view.alpha = currentAlpha
            view.adoptPresentationTransform(currentTransform)
        }
        view.layer.removeAllAnimations()
    }

    @MainActor private func apply(_ command: Command, to view: AyuBridgeView) {
        let args = command.arguments
        @MainActor func number(_ index: Int) -> CGFloat { return CGFloat(args[index].number ?? 0) }
        if AyuBridgeViewMembers.apply(command, to: view) { return }
        defer { AyuBridgeViewMembers.didApply(command, to: view) }
        switch command.method {
        case "setAlpha": view.alpha = number(0)
        // `View.setX`: the translation that puts the view there from where the layout last left it.
        case "setX": view.translationX = number(0) - (view.center.x - view.bounds.width / 2); view.updateTransform()
        case "setY": view.translationY = number(0) - (view.center.y - view.bounds.height / 2); view.updateTransform()
        case "setTranslationX": view.translationX = number(0); view.updateTransform()
        case "setTranslationY": view.translationY = number(0); view.updateTransform()
        case "setRotation":
            if let rotation = args.first?.number { view.bridgeRotation = CGFloat(rotation); view.updateTransform() }
        case "setRotationX":
            if let rotation = args.first?.number { view.bridgeRotationX = CGFloat(rotation); view.updateTransform() }
        case "setRotationY":
            if let rotation = args.first?.number { view.bridgeRotationY = CGFloat(rotation); view.updateTransform() }
         case "setPivotX":
             if let pivot = args.first?.number, pivot.isFinite, abs(pivot) <= 100_000 {
                 view.pivotX = CGFloat(pivot); view.updatePivot()
             }
         case "setPivotY":
             if let pivot = args.first?.number, pivot.isFinite, abs(pivot) <= 100_000 {
                 view.pivotY = CGFloat(pivot); view.updatePivot()
             }
         case "setCameraDistance":
             if let distance = args.first?.number, distance.isFinite, distance > 0, distance <= 1_000_000 {
                 view.cameraDistance = CGFloat(distance); view.updateTransform()
             }
        case "setScaleX": view.scaleX = number(0); view.updateTransform()
        case "setScaleY": view.scaleY = number(0); view.updateTransform()
        case "setVisibility":
            view.visibility = Int(number(0)); view.isHidden = view.visibility != 0
            if view.indeterminateProgressBar != nil {
                if view.visibility == 0 { view.indeterminateProgressBar?.startAnimating() }
                else { view.indeterminateProgressBar?.stopAnimating() }
            }
            view.invalidateBridgeLayout()
        case "setId":
            if let identifier = args.first?.integer, let bounded = Int32(exactly: identifier) { view.bridgeID = bounded }
        case "setEnabled":
            let enabled = args.first?.bool ?? false
            view.setBridgeEnabled(enabled)
        case "setFocusable":
            if let focusable = args.first?.bool { view.setBridgeFocusable(focusable, inTouchMode: false) }
        case "setFocusableInTouchMode":
            if let focusable = args.first?.bool { view.setBridgeFocusable(focusable, inTouchMode: true) }
        case "setSelected":
            if let selected = args.first?.bool { view.bridgeSelected = selected; view.refreshBackgroundState() }
        case "setClickable":
            if let clickable = args.first?.bool { view.setBridgeClickable(clickable) }
        case "setMinimumWidth":
            if let width = args.first?.integer { view.bridgeMinimumWidth = CGFloat(width); view.invalidateBridgeLayout() }
        case "setMinimumHeight":
            if let height = args.first?.integer { view.bridgeMinimumHeight = CGFloat(height); view.invalidateBridgeLayout() }
        case "setElevation":
            if let elevation = args.first?.number {
                view.bridgeElevation = CGFloat(elevation)
                view.layer.zPosition = CGFloat(elevation)
            }
        case "setClipChildren":
            if let clips = args.first?.bool {
                view.bridgeClipChildren = clips
                view.childContainer.clipsToBounds = clips
            }
        case "requestLayout": view.invalidateBridgeLayout()
        case "shakeView": view.shake()
        case "invalidate": view.setNeedsDisplay()
        case "clearFocus": _ = view.textInput?.resignFirstResponder()
        case "setBackgroundColor":
            view.removeButtonBackground()
            view.forgetBackgroundStates()
            view.bridgeBackgroundColor = AyuBridgeUI.color(args[0].number ?? 0)
            view.backgroundShape = 0
            view.backgroundCornerRadius = 0
            view.backgroundStrokeWidth = 0
            view.backgroundStrokeColor = nil
            view.bridgeHasOutline = true
            view.updateBackgroundStyle()
        case "setBackgroundStyle":
            view.removeButtonBackground()
            let style = args[0].object ?? [:]
            if let states = style["state_list"]?.array {
                // A StateListDrawable: the entry matching the view's state is applied as the background it is.
                view.setBackgroundStates(states) { [weak self, weak view] method, arguments in
                    guard let self, let view else { return }
                    self.apply(Command(owner: command.owner, generation: command.generation, handle: command.handle, method: method,
                                       arguments: arguments, backgroundDrawableHandle: nil, layoutClassName: nil, layoutHandle: nil), to: view)
                }
                break
            }
            view.forgetBackgroundStates()
            view.bridgeBackgroundColor = AyuBridgeUI.color(style["color"]?.number ?? 0)
            view.backgroundShape = Int(style["shape"]?.number ?? 0)
            view.backgroundCornerRadius = CGFloat(style["corner_radius"]?.number ?? 0)
            view.backgroundStrokeWidth = CGFloat(style["stroke_width"]?.number ?? 0)
            view.bridgeHasOutline = true
            if let strokeColor = style["stroke_color"]?.number {
                view.backgroundStrokeColor = AyuBridgeUI.color(strokeColor).cgColor
            } else {
                view.backgroundStrokeColor = nil
            }
            view.updateBackgroundStyle()
        case "clearBackground":
            view.removeButtonBackground()
            view.forgetBackgroundStates()
            view.bridgeBackgroundColor = .clear
            view.backgroundShape = 0
            view.backgroundCornerRadius = 0
            view.backgroundStrokeWidth = 0
            view.backgroundStrokeColor = nil
            view.bridgeHasOutline = false
            view.updateBackgroundStyle()
        case "setClipToOutline":
            if let enabled = args.first?.bool {
                view.bridgeClipToOutline = enabled
                view.updateClipOutline()
            }
        case "setFillViewport":
            guard Self.isScrollViewClass(view.className), let enabled = args.first?.bool else { break }
            view.scrollFillViewport = enabled
            view.invalidateBridgeLayout()
        case "setVerticalScrollBarEnabled":
            guard view.className == "android.widget.ScrollView", let enabled = args.first?.bool else { break }
            view.scrollingView?.showsVerticalScrollIndicator = enabled
        case "setHorizontalScrollBarEnabled":
            guard view.className == "android.widget.HorizontalScrollView", let enabled = args.first?.bool else { break }
            view.scrollingView?.showsHorizontalScrollIndicator = enabled
        case "setClipToPadding":
            guard Self.isScrollViewClass(view.className) else { break }
            view.scrollingView?.clipsToBounds = true
        case "setOverScrollNever":
            guard Self.isScrollViewClass(view.className) else { break }
            view.scrollingView?.bounces = false
        case "setMax":
            guard let maximum = args.first?.integer, let progress = view.progressBar else { break }
            view.progressMaximum = maximum
            view.progressValue = min(view.progressValue, maximum)
            progress.setProgress(Self.progressFraction(view.progressValue, maximum: maximum), animated: false)
        case "setProgress":
            guard let value = args.first?.integer, let progress = view.progressBar else { break }
            view.progressValue = min(max(0, value), view.progressMaximum)
            progress.setProgress(Self.progressFraction(view.progressValue, maximum: view.progressMaximum), animated: false)
        case "setProgressTintColor":
            guard let progress = view.progressBar else { break }
            if let color = args.first?.integer { progress.progressTintColor = Self.color(Double(color)) }
            else { progress.progressTintColor = nil }
        case "setButtonTintColor":
            guard let button = view.checkBoxButton else { break }
            button.tintColor = args.first?.integer.map { Self.color(Double($0)) } ?? .systemBlue
            view.switchControl?.onTintColor = args.first?.integer.map { Self.color(Double($0)) }
        case "setChecked":
            if let checked = args.first?.bool { view.setBridgeChecked(checked, notify: true) }
        case "setOnCheckedChangeListener":
            view.checkedChangeCallbackID = args.first?["$callback"].string
        case "performHapticFeedback":
            if let feedback = args.first?.integer { view.performBridgeHapticFeedback(feedback) }
        case "setOnScrollChangeListener":
            view.setScrollListener(args.first?["$callback"].string)
        case "scrollTo", "smoothScrollTo", "scrollBy", "smoothScrollBy":
            guard Self.isScrollViewClass(view.className), let scroll = view.scrollingView,
                  let x = args.first?.integer, let y = args.last?.integer else { break }
            let relative = command.method == "scrollBy" || command.method == "smoothScrollBy"
            let animated = command.method == "smoothScrollTo" || command.method == "smoothScrollBy"
            if view.className == "android.widget.ScrollView" {
                let maximum = max(0, scroll.contentSize.height - scroll.bounds.height)
                let requested = (relative ? scroll.contentOffset.y : 0) + CGFloat(y)
                scroll.setContentOffset(CGPoint(x: 0, y: min(max(0, requested), maximum)), animated: animated)
            } else {
                let maximum = max(0, scroll.contentSize.width - scroll.bounds.width)
                let requested = (relative ? scroll.contentOffset.x : 0) + CGFloat(x)
                scroll.setContentOffset(CGPoint(x: min(max(0, requested), maximum), y: 0), animated: animated)
            }
        case "setOutlineProvider":
            if let isBackground = args.first?.bool {
                view.bridgeOutlineProviderIsBackground = isBackground
                view.updateClipOutline()
            }
        case "setText":
            view.setTextValue(args[0].string ?? "", notifyTextWatchers: true); view.invalidateBridgeLayout()
        case "setContentDescription":
            view.setContentDescription(args.first?.string)
        case "setTextColor":
            let color = AyuBridgeUI.textColor(args[0].number ?? 0)
            view.label?.textColor = color; view.textField?.textColor = color; view.textView?.textColor = color
            view.checkBoxButton?.setTitleColor(color, for: .normal)
        case "setTextSize", "setTextSizeSP":
            // `setTextSize` carries pixels of the unit model, which are points; `setTextSizeSP` carries sp.
            let size = CGFloat(AyuBridgeDisplayUnits.pixels(
                command.method == "setTextSizeSP" ? .scaled(Double(number(0))) : .pixels(Double(number(0))),
                fontScale: AyuBridgeDisplayUnits.fontScale(view.traitCollection)))
            view.label?.font = AyuBridgeUI.textFont(size: size, style: view.textTypefaceStyle)
            view.textField?.font = AyuBridgeUI.textFont(size: size, style: view.textTypefaceStyle)
            view.textView?.font = view.textField?.font
            view.checkBoxButton?.titleLabel?.font = AyuBridgeUI.textFont(size: size, style: view.textTypefaceStyle)
            view.invalidateBridgeLayout()
        case "setTypefaceStyle":
            let style = args[0].integer ?? 0
            view.textTypefaceStyle = style
            let size = view.label?.font.pointSize ?? view.textField?.font?.pointSize ?? 14
            view.label?.font = AyuBridgeUI.textFont(size: size, style: style)
            view.textField?.font = AyuBridgeUI.textFont(size: size, style: style)
            view.textView?.font = view.textField?.font
            view.checkBoxButton?.titleLabel?.font = AyuBridgeUI.textFont(size: size, style: style)
            view.invalidateBridgeLayout()
        case "setInputType":
            guard let field = view.textField, let flags = args[0].integer else { break }
            // `TextView.isPasswordInputType`: a text or web password and a number password hide their text;
            // a visible password (0x90) shows it.
            let kind = flags & 0xF, variation = flags & 0xFF0
            field.isSecureTextEntry = (kind == 1 && (variation == 0x80 || variation == 0xE0)) || (kind == 2 && variation == 0x10)
            // Android offers no suggestions for a visible password.
            // `TYPE_CLASS_NUMBER`: Android's `DigitsKeyListener` shows a number pad and takes digits alone.
            view.takesDigitsOnly = kind == 2
            field.keyboardType = kind == 2 ? .numberPad : .default
            let uncorrected = flags & 0x8_0000 != 0 || (kind == 1 && variation == 0x90) || kind == 2 || view.editFilterCallback != nil
            field.autocorrectionType = uncorrected ? .no : .default
            field.spellCheckingType = uncorrected ? .no : .default
            view.updateInputLineMode(command.method, args)
            view.textView?.autocorrectionType = field.autocorrectionType
            view.textView?.spellCheckingType = field.spellCheckingType
        case "setScaleType":
            switch args[0].string {
            case "CENTER": view.image?.contentMode = .center
            case "FIT_XY": view.image?.contentMode = .scaleToFill
            case "FIT_CENTER", "CENTER_INSIDE": view.image?.contentMode = .scaleAspectFit
            case "CENTER_CROP": view.image?.contentMode = .scaleAspectFill
            case "MATRIX": view.image?.contentMode = .topLeft
            default: break
            }
            view.image?.clipsToBounds = true
        case "setEllipsize":
            let mode = args[0].string
            switch mode {
            case "END": view.label?.lineBreakMode = .byTruncatingTail
            case "START": view.label?.lineBreakMode = .byTruncatingHead
            case "MIDDLE": view.label?.lineBreakMode = .byTruncatingMiddle
            default: view.label?.lineBreakMode = .byWordWrapping
            }
            view.invalidateBridgeLayout()
        case "setTextAlignment":
            guard let value = args.first?.integer, let label = view.label else { break }
            let isRTL = label.effectiveUserInterfaceLayoutDirection == .rightToLeft
            switch value {
            case 0: label.bridgeTextAlignment = .natural
            case 1: label.bridgeTextAlignment = view.gravity.textAlignment(for: label.effectiveUserInterfaceLayoutDirection)
            case 2, 5: label.bridgeTextAlignment = isRTL ? .right : .left
            case 3, 6: label.bridgeTextAlignment = isRTL ? .left : .right
            case 4: label.bridgeTextAlignment = .center
            default: break
            }
            view.invalidateBridgeLayout()
        case "setHint": view.setHint(args[0].string ?? "")
        case "setHintTextColor": view.setHintColor(AyuBridgeUI.textColor(args[0].number ?? 0))
        case "setSingleLine":
            if let value = args.first {
                view.updateInputLineMode(command.method, args)
                try? view.textLayoutOptions.setSingleLine(value, supportsMultiline: view.label != nil || view.textView != nil)
                view.label?.numberOfLines = view.textLayoutOptions.numberOfLines
                view.invalidateBridgeLayout()
            }
        case "setMinLines":
            if let value = args.first {
                view.updateInputLineMode(command.method, args)
                try? view.textLayoutOptions.setMinimumLines(value, supportsMultiline: view.label != nil || view.textView != nil)
                view.invalidateBridgeLayout()
            }
        case "setMaxLines":
            if let value = args.first {
                view.updateInputLineMode(command.method, args)
                try? view.textLayoutOptions.setMaximumLines(value, supportsMultiline: view.label != nil || view.textView != nil)
                view.label?.numberOfLines = view.textLayoutOptions.numberOfLines
                view.invalidateBridgeLayout()
            }
        case "setGravity":
            if let value = args.first, let gravity = try? AyuBridgeViewGravity(value) {
                view.gravity = gravity
                view.label?.bridgeGravity = gravity
                if let textField = view.textField {
                    view.textView?.textAlignment = gravity.textAlignment(for: textField.effectiveUserInterfaceLayoutDirection)
                    textField.textAlignment = gravity.textAlignment(for: textField.effectiveUserInterfaceLayoutDirection)
                }
                view.invalidateBridgeLayout()
            }
        case "setOrientation": view.orientation = Int(number(0)); view.invalidateBridgeLayout()
        case "setPadding": view.padding = UIEdgeInsets(top: number(1), left: number(0), bottom: number(3), right: number(2)); view.invalidateBridgeLayout()
        case "setLayoutParams": view.parameters = args[0].object ?? [:]; view.invalidateBridgeLayout()
        case "setFrame":
            // Explicit geometry is applied by the parent during its layout pass.
            view.parameters = ["x": args[0], "y": args[1], "width": args[2], "height": args[3]]
            view.invalidateBridgeLayout()
        case "addView":
            if let child = self.views[args[0]["$handle"].string ?? ""], child.owner == view.owner {
                if args.count == 2, let parameters = args[1].object { child.parameters = parameters }
                if args.count == 3, let parameters = args[1].object { child.parameters = parameters }
                if args.count == 3, let index = args[2].integer {
                    view.childContainer.insertSubview(child, at: Int(index))
                } else {
                    view.childContainer.addSubview(child)
                }
                view.invalidateBridgeLayout()
            }
        case "removeView":
            if let child = self.views[args[0]["$handle"].string ?? ""], child.superview === view.childContainer { child.removeFromSuperview(); view.invalidateBridgeLayout() }
        case "removeAllViews": for child in view.bridgeChildren { child.removeFromSuperview() }; view.invalidateBridgeLayout()
        case "bringToFront": view.superview?.bringSubviewToFront(view)
        case "setOnClickListener":
            view.clickCallback = args[0]["$callback"].string
            if view.clickCallback != nil { view.setBridgeClickable(true) }
            view.updateRecognizers()
        case "setOnKeyListener":
            view.keyCallback = args[0]["$callback"].string
        case "setAdjustViewBounds":
            if let adjust = args.first?.bool {
                view.bridgeAdjustViewBounds = adjust
                // Android: "if (adjustViewBounds) setScaleType(ScaleType.FIT_CENTER)".
                if adjust { view.image?.contentMode = .scaleAspectFit }
                view.invalidateBridgeLayout()
            }
        case "setOnTouchListener":
            view.touchCallback = args[0]["$callback"].string; view.isUserInteractionEnabled = true
            if view.touchCallback != nil { AyuBridgeTouch.prepareAncestors(of: view) }
        case "addTextChangedListener":
            if let registration = args.first?.object,
               let handle = registration["listener_handle"]?.string,
               let callbacks = registration["callbacks"]?.object {
                view.addTextWatcher(handle: handle, callbacks: callbacks.compactMapValues(\.string))
            }
        case "removeTextChangedListener":
            if let handle = args.first?["listener_handle"].string { view.removeTextWatcher(handle: handle) }
        case "setImageAnimation":
            if let id = args.first?.string { AyuBridgeAnimatedImages.shared.attach(view, animation: id) }
        case "setImageBase64":
            AyuBridgeAnimatedImages.shared.detach(view)
            if let text = args[0].string, let data = Data(base64Encoded: text) { view.setBridgeImage(UIImage(data: data)) }
        case "setImageBitmap":
            AyuBridgeAnimatedImages.shared.detach(view)
            if let token = args.first?.string, let image = AyuBridgeImageSnapshots.shared.take(token) { view.setBridgeImage(UIImage(cgImage: image)) }
        case "clearImage":
            AyuBridgeAnimatedImages.shared.detach(view)
            view.setBridgeImage(nil)
        case "setImageIcon":
            AyuBridgeAnimatedImages.shared.detach(view)
            if args.count == 2, let kind = args[0].string, let name = args[1].string {
                let icon: AyuPluginIcon = kind == "asset" ? .asset(name) : .symbol(name)
                view.setBridgeImage(icon.image()?.withRenderingMode(.alwaysTemplate))
            }
        case "setColorFilter": view.setBridgeColorFilter(args.first?.object.flatMap { try? AyuBridgePorterDuff.Filter(state: $0) })
        case "unmount": self.mountedRoots[command.owner]?.remove(command.handle); view.removeFromSuperview()
        case "animate":
            let options = args[0].object ?? [:]
            let duration = max(0, options["duration_ms"]?.number ?? 250)
            let delay = max(0, options["start_delay_ms"]?.number ?? 0)
            let alpha = options["alpha"]?.number
            let x = options["translation_x"]?.number
            let y = options["translation_y"]?.number
            let hasTransformTarget = x != nil || y != nil
                || options["scale_x"]?.number != nil || options["scale_y"]?.number != nil
                || options["rotation"]?.number != nil || options["rotation_x"]?.number != nil
                || options["rotation_y"]?.number != nil

            // Keep animation work native. A plugin may configure a Java
            // interpolator, but no callback is made for intermediate frames.
            self.stopAnimator(for: command.handle, view: view, preservingCurrent: true)
            let interpolator = options["interpolator"]?.object?["class"]?.string
            let interpolatorState = options["interpolator"]?.object?["state"]?.object ?? [:]
            @MainActor func applyFinalValues() {
                if let alpha { view.alpha = CGFloat(alpha) }
                if let x { view.translationX = CGFloat(x) }
                if let y { view.translationY = CGFloat(y) }
                if let scaleX = options["scale_x"]?.number { view.scaleX = CGFloat(scaleX) }
                if let scaleY = options["scale_y"]?.number { view.scaleY = CGFloat(scaleY) }
                if let rotation = options["rotation"]?.number { view.bridgeRotation = CGFloat(rotation) }
                if let rotationX = options["rotation_x"]?.number { view.bridgeRotationX = CGFloat(rotationX) }
                if let rotationY = options["rotation_y"]?.number { view.bridgeRotationY = CGFloat(rotationY) }
                if hasTransformTarget {
                    view.updateTransform()
                } else {
                    view.updateTransformPreservingOverride()
                }
            }
            if UIAccessibility.isReduceMotionEnabled || duration <= 0 {
                applyFinalValues()
                if let callbackID = command.animationCompletionCallbackID {
                    self.callback(command.owner, command.generation, callbackID, [])
                }
                return
            }
            let animator: UIViewPropertyAnimator
            switch interpolator {
            case "android.view.animation.OvershootInterpolator":
                let tension = interpolatorState["parameter"]?.number ?? 2
                let timing = UICubicTimingParameters(
                    controlPoint1: CGPoint(x: 1.0 / 3.0, y: (tension + 3) / 3.0),
                    controlPoint2: CGPoint(x: 2.0 / 3.0, y: 1)
                )
                animator = UIViewPropertyAnimator(duration: duration / 1000.0, timingParameters: timing)
            case "android.view.animation.LinearInterpolator":
                animator = UIViewPropertyAnimator(duration: duration / 1000.0, curve: .linear)
            case "android.view.animation.DecelerateInterpolator":
                // This cubic is exactly 1 - (1 - t)^2 (Android's default
                // factor 1). Other factors are not cubic curves and must be
                // rejected by the worker-side host rather than silently
                // claiming Android timing parity here.
                let timing = UICubicTimingParameters(
                    controlPoint1: CGPoint(x: 1.0 / 3.0, y: 2.0 / 3.0),
                    controlPoint2: CGPoint(x: 2.0 / 3.0, y: 1)
                )
                animator = UIViewPropertyAnimator(duration: duration / 1000.0, timingParameters: timing)
            default:
                animator = UIViewPropertyAnimator(duration: duration / 1000.0, curve: .easeInOut)
            }
            animator.addAnimations {
                applyFinalValues()
            }
            animator.addCompletion { [weak self, weak animator] position in
                guard let self, let animator,
                      self.generations[command.owner] == command.generation,
                      self.propertyAnimators[command.handle] === animator else { return }
                self.propertyAnimators.removeValue(forKey: command.handle)
                guard position == .end, let callbackID = command.animationCompletionCallbackID else { return }
                self.callback(command.owner, command.generation, callbackID, [])
            }
            self.propertyAnimators[command.handle] = animator
            if delay > 0 {
                animator.startAnimation(afterDelay: delay / 1000.0)
            } else {
                animator.startAnimation()
            }
        default: preconditionFailure("UI command must be validated on the worker")
        }
    }

    @MainActor func cancelAnimations(owner: String, handle: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        // Apply any queued animate command before canceling. This preserves
        // worker submission order without making main wait for Python.
        self.flush()
        guard let view = self.views[handle], view.owner == owner else { return }
        self.stopAnimator(for: handle, view: view, preservingCurrent: true)
    }

    @MainActor private static func color(_ raw: Double) -> UIColor {
        let color = UInt32(truncatingIfNeeded: Int64(raw))
        return UIColor(red: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255, blue: CGFloat(color & 255) / 255, alpha: CGFloat((color >> 24) & 255) / 255)
    }

    /// Theme markers from the application adapter resolve to dynamic iOS
    /// colours; every other value is the plugin's ARGB colour.
    @MainActor private static func textColor(_ raw: Double) -> UIColor {
        let marker = Int64(raw)
        if marker == 0x0100_0001 { return .label }
        if marker == 0x0100_0002 { return .secondaryLabel }
        return self.color(raw)
    }

    @MainActor private static func isShown(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let candidate = current {
            if candidate.isHidden { return false }
            current = candidate.superview
        }
        return true
    }

    @MainActor fileprivate static func isScrollViewClass(_ className: String) -> Bool {
        className == "android.widget.ScrollView" || className == "android.widget.HorizontalScrollView"
    }

    @MainActor private static func progressFraction(_ value: Int64, maximum: Int64) -> Float {
        guard maximum > 0 else { return 0 }
        return Float(min(max(0, value), maximum)) / Float(maximum)
    }

    @MainActor private static func textFont(size: CGFloat, style: Int64) -> UIFont {
        if let typeface = AyuBridgeTypefaceValue(packed: style) { return typeface.font(size: size) }
        guard style != 0 else { return .systemFont(ofSize: size) }
        if style == 1 { return .boldSystemFont(ofSize: size) }
        if style == 2 { return .italicSystemFont(ofSize: size) }
        let bold = UIFont.boldSystemFont(ofSize: size)
        let symbolicTraits = bold.fontDescriptor.symbolicTraits.union(.traitItalic)
        let traits = bold.fontDescriptor.withSymbolicTraits(symbolicTraits) ?? bold.fontDescriptor
        return UIFont(descriptor: traits, size: size)
    }
}

/// The subset of Android text layout options that can be modeled by UILabel, the
/// multi-line editor and bounded intrinsic sizing. A single-line UITextField
/// rejects the multiline-only minimum-line operation.
struct AyuBridgeTextLayoutOptions: Equatable {
    private(set) var isSingleLine = false
    private(set) var minimumLines = 0
    private(set) var maximumLines: Int?

    var numberOfLines: Int { self.isSingleLine ? 1 : (self.maximumLines ?? 0) }

    mutating func setSingleLine(_ value: AyuBridgeValue, supportsMultiline: Bool) throws {
        let singleLine: Bool
        if let boolean = value.bool {
            singleLine = boolean
        } else if let number = value.number, number.isFinite, number == 0 || number == 1 {
            singleLine = number == 1
        } else {
            throw AyuBridgeFailure("invalid_arguments", "Expected a boolean line mode")
        }
        guard supportsMultiline || singleLine else {
            throw AyuBridgeFailure.unsupported("EditText.setSingleLine(false)")
        }
        self.isSingleLine = singleLine
    }

    mutating func setMinimumLines(_ value: AyuBridgeValue, supportsMultiline: Bool) throws {
        guard supportsMultiline else { throw AyuBridgeFailure.unsupported("EditText.setMinLines") }
        guard let number = value.number, number.isFinite, (0...64).contains(number), number.rounded() == number else {
            throw AyuBridgeFailure("invalid_arguments", "Invalid minimum line count")
        }
        self.minimumLines = Int(number)
    }

    mutating func setMaximumLines(_ value: AyuBridgeValue, supportsMultiline: Bool) throws {
        guard supportsMultiline else { throw AyuBridgeFailure.unsupported("EditText.setMaxLines") }
        guard let number = value.integer, (1...64).contains(number) else {
            throw AyuBridgeFailure("invalid_arguments", "Invalid maximum line count")
        }
        self.maximumLines = Int(number)
    }

    func minimumHeight(lineHeight: Double) -> Double {
        guard lineHeight.isFinite, lineHeight > 0 else { return 0 }
        let effectiveLines = self.isSingleLine ? min(self.minimumLines, 1) : self.minimumLines
        return Double(effectiveLines) * lineHeight
    }
}

/// Explicit Android Gravity bit subset used by TextView and LinearLayout.
/// Fill, clip, display-clipping, and unknown bits are rejected rather than
/// treated as a successful no-op.
struct AyuBridgeViewGravity: Equatable {
    enum Horizontal: Equatable {
        case unspecified
        case left
        case center
        case right
        case start
        case end
    }

    enum Vertical: Equatable {
        case unspecified
        case top
        case center
        case bottom
    }

    let rawValue: Int64
    let horizontal: Horizontal
    let vertical: Vertical

    static let defaultValue = AyuBridgeViewGravity(rawValue: 0, horizontal: .unspecified, vertical: .unspecified)

    private init(rawValue: Int64, horizontal: Horizontal, vertical: Vertical) {
        self.rawValue = rawValue
        self.horizontal = horizontal
        self.vertical = vertical
    }

    init(_ value: AyuBridgeValue) throws {
        guard let number = value.number, number.isFinite, number.rounded() == number,
              number >= 0, number <= Double(0x0080_0077) else {
            throw AyuBridgeFailure("invalid_arguments", "Gravity must be a nonnegative integer")
        }
        let rawValue = Int64(number)
        let horizontalBits = rawValue & 0x7
        let verticalBits = rawValue & 0x70
        let relative = rawValue & 0x0080_0000 != 0
        let supportedMask: Int64 = 0x0080_0077
        guard rawValue & ~supportedMask == 0 else {
            throw AyuBridgeFailure("invalid_arguments", "Gravity contains unsupported flags")
        }

        let horizontal: Horizontal
        if relative {
            switch horizontalBits {
            case 3: horizontal = .start
            case 5: horizontal = .end
            default: throw AyuBridgeFailure("invalid_arguments", "Invalid relative horizontal gravity")
            }
        } else {
            switch horizontalBits {
            case 0: horizontal = .unspecified
            case 1: horizontal = .center
            case 3: horizontal = .left
            case 5: horizontal = .right
            default: throw AyuBridgeFailure("invalid_arguments", "Invalid horizontal gravity")
            }
        }

        let vertical: Vertical
        switch verticalBits {
        case 0: vertical = .unspecified
        case 16: vertical = .center
        case 48: vertical = .top
        case 80: vertical = .bottom
        default: throw AyuBridgeFailure("invalid_arguments", "Invalid vertical gravity")
        }

        self.init(rawValue: rawValue, horizontal: horizontal, vertical: vertical)
    }

    func horizontalOffset(available: CGFloat, extent: CGFloat, direction: UIUserInterfaceLayoutDirection) -> CGFloat {
        switch self.horizontal {
        case .unspecified, .left: return 0
        case .center: return (available - extent) / 2
        case .right: return available - extent
        case .start: return direction == .rightToLeft ? available - extent : 0
        case .end: return direction == .rightToLeft ? 0 : available - extent
        }
    }

    func verticalOffset(available: CGFloat, extent: CGFloat) -> CGFloat {
        switch self.vertical {
        case .unspecified, .top: return 0
        case .center: return (available - extent) / 2
        case .bottom: return available - extent
        }
    }

    func textAlignment(for direction: UIUserInterfaceLayoutDirection) -> NSTextAlignment {
        switch self.horizontal {
        case .unspecified, .left: return .left
        case .center: return .center
        case .right: return .right
        case .start: return direction == .rightToLeft ? .right : .left
        case .end: return direction == .rightToLeft ? .left : .right
        }
    }
}

struct AyuBridgeLinearLayoutWeights {
    /// `weightSum` above zero is `LinearLayout.setWeightSum`: the divisor instead of the children's total.
    static func distribute(remaining: CGFloat, weights: [Double], weightSum: Double = 0) -> [CGFloat] {
        guard remaining.isFinite, remaining > 0 else { return Array(repeating: 0, count: weights.count) }
        let validWeights = weights.map { $0.isFinite && $0 > 0 ? $0 : 0 }
        let total = weightSum.isFinite && weightSum > 0 ? weightSum : validWeights.reduce(0, +)
        guard total.isFinite, total > 0 else { return Array(repeating: 0, count: weights.count) }
        return validWeights.map { CGFloat(Double(remaining) * $0 / total) }
    }
}

// Legacy (non-configuration) buttons have no non-deprecated image inset API;
// the protocol witness keeps the deprecated call out of warning-checked code.
private protocol AyuBridgeLegacyButtonInsets {
    func setLegacyImageInsets(_ insets: UIEdgeInsets)
}

extension UIButton: AyuBridgeLegacyButtonInsets {
    @available(iOS, deprecated: 15.0)
    fileprivate func setLegacyImageInsets(_ insets: UIEdgeInsets) {
        self.imageEdgeInsets = insets
    }
}

/// The field of a plain `EditText`.
final class AyuBridgePlainField: UITextField {
    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        if AyuBridgeView.holdsMarkedText(markedText, in: self) { return }
        super.setMarkedText(markedText, selectedRange: selectedRange)
    }
}

final class AyuBridgeTextLabel: UILabel {
    var bridgeGravity = AyuBridgeViewGravity.defaultValue {
        didSet { self.setNeedsDisplay() }
    }
    var bridgeTextAlignment: NSTextAlignment? {
        didSet { self.setNeedsDisplay() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.textAlignment = self.bridgeTextAlignment ?? self.bridgeGravity.textAlignment(for: self.effectiveUserInterfaceLayoutDirection)
    }

    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines numberOfLines: Int) -> CGRect {
        let textRect = super.textRect(forBounds: bounds, limitedToNumberOfLines: numberOfLines)
        let y = bounds.minY + self.bridgeGravity.verticalOffset(available: bounds.height, extent: textRect.height)
        return CGRect(x: textRect.minX, y: y, width: textRect.width, height: textRect.height)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: self.textRect(forBounds: rect, limitedToNumberOfLines: self.numberOfLines))
    }
}

final class AyuBridgeView: UIView, UITextFieldDelegate, UITextViewDelegate {
    private struct TextWatcherRegistration {
        let handle: String
        let callbacks: [String: String]
    }

    let owner: String
    let className: String
    let label: AyuBridgeTextLabel?
    let checkBoxButton: UIButton?
    /// Telegram's `EditTextBoldCursor` is an `EditText`.
    static func isEditTextClass(_ name: String) -> Bool {
        name == "android.widget.EditText" || name == "org.telegram.ui.Components.EditTextBoldCursor"
    }

    let textField: UITextField?
    /// The editor of a multi-line `EditText`; it replaces `textField` on screen, which keeps its settings.
    private(set) var textView: AyuBridgeMultilineInput?
    private(set) var inputLineMode = AyuBridgeInputLineMode.unspecified
    /// The control the user types in.
    var textInput: (UIView & UITextInput)? { self.textView ?? self.textField }
    var inputText: String { (self.textView?.text ?? self.textField?.text) ?? "" }
    var inputEnabled: Bool { self.textView?.isEditable ?? self.textField?.isEnabled ?? false }
    let image: UIImageView?
    let scrollingView: UIScrollView?
    let progressBar: UIProgressView?
    let indeterminateProgressBar: UIActivityIndicatorView?
    /// The wheel of a `NumberPicker` (Android's or Telegram's).
    let numberPicker: AyuBridgeNumberPickerView?
    let seekBar: AyuBridgeSeekBarView?
    /// The thumb of a `Switch`, at the end of its text (`checkBoxButton`).
    let switchControl: UISwitch?
    /// What `View.measure` answered, until the layout gives the view another size.
    var bridgeMeasured: (size: CGSize, bounds: CGSize)?
    var progressMaximum: Int64 = 100
    var progressValue: Int64 = 0
    var bridgeChecked = false
    var checkedChangeCallbackID: String?
    var hintColor: UIColor = .secondaryLabel
    /// `LinearLayout` is horizontal until `setOrientation`.
    var orientation = 0
    var visibility = 0
    var parameters: [String: AyuBridgeValue] = ["width": .number(-2), "height": .number(-2)]
    var padding = UIEdgeInsets.zero
    var textLayoutOptions = AyuBridgeTextLayoutOptions()
    var gravity = AyuBridgeViewGravity.defaultValue
    var bridgeEnabled = true
    /// A field without a key listener: no typing, no keyboard; its text can still be selected and set.
    var bridgeReadOnly = false
    var scrollChanged: ((AyuBridgeView) -> Void)?
    private var scrollListener: String?
    private var lastScrollPosition: (x: Int64, y: Int64) = (0, 0)
    private var scrollEventPending = false
    /// `View.setFocusable` / `setFocusableInTouchMode`. A field starts with both, as Android's `EditText`, any other
    /// view with neither. UIKit is always in touch mode, so a view takes the focus only with both.
    private var focusableSet: Bool?
    private var touchFocusableSet: Bool?
    var bridgeFocusable: Bool { self.focusableSet ?? (self.textInput != nil) }
    var bridgeFocusableInTouchMode: Bool { self.touchFocusableSet ?? (self.textInput != nil) }
    var takesFocus: Bool { self.bridgeFocusable && self.bridgeFocusableInTouchMode }

    /// Android: `setFocusableInTouchMode(true)` makes the view focusable too, `setFocusable(false)` clears both.
    @MainActor func setBridgeFocusable(_ focusable: Bool, inTouchMode: Bool) {
        if inTouchMode {
            self.touchFocusableSet = focusable
            if focusable { self.focusableSet = true }
        } else {
            self.focusableSet = focusable
            if !focusable { self.touchFocusableSet = false }
        }
        if !self.takesFocus, self.textInput?.isFirstResponder == true { _ = self.textInput?.resignFirstResponder() }
    }

    func textFieldShouldBeginEditing(_ textField: UITextField) -> Bool { self.takesFocus }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        // Android sends the listener the key down, then up. Its answer cannot be waited for: the key is not consumed.
        if let key = self.keyCallback {
            for action in [Int64(0), 1] {
                self.callback?(key, [.integer(66), .object(["$key_event": .object(["action": .integer(action), "code": .integer(66)])])])
            }
        }
        return true
    }
    func textViewShouldBeginEditing(_ textView: UITextView) -> Bool { self.takesFocus }
    var bridgeSelected = false
    var textTypefaceStyle: Int64 = 0
    let members = AyuBridgeViewMemberState()
    var translationX: CGFloat = 0
    var translationY: CGFloat = 0
    var bridgeRotation: CGFloat = 0
    var bridgeRotationX: CGFloat = 0
    var bridgeRotationY: CGFloat = 0
    var pivotX: CGFloat?
    var pivotY: CGFloat?
    var cameraDistance: CGFloat = 10_000
    private var presentationTransformOverride: CATransform3D?
    private var presentationTransformPivotOffset: CGPoint?
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var bridgeID: Int32 = -1
    var bridgeMinimumWidth: CGFloat = 0
    var bridgeMinimumHeight: CGFloat = 0
    var bridgeElevation: CGFloat = 0
    var bridgeClipChildren = false
    var bridgeClipToOutline = false
    var bridgeOutlineProviderIsBackground = true
    var scrollFillViewport = false
    var bridgeHasOutline = false
    private(set) var bridgeClickable = false
    var bridgeBackgroundColor: UIColor = .clear
    private var bridgeOriginalImage: UIImage?
    private var bridgeColorFilter: AyuBridgePorterDuff.Filter?
    var backgroundShape = 0
    var backgroundCornerRadius: CGFloat = 0
    var backgroundStrokeWidth: CGFloat = 0
    var backgroundStrokeColor: CGColor?
    private var ovalBackgroundLayer: CAShapeLayer?
    private var clipOutlineMask: CAShapeLayer?
    var clickCallback: String?
    var touchCallback: String?
    /// `View.setOnKeyListener`. UIKit reports one key Android reports too: Enter of a single-line field.
    var keyCallback: String?
    /// `ImageView.setAdjustViewBounds`: a dimension the layout leaves to the view follows the picture's aspect ratio.
    var bridgeAdjustViewBounds = false
    let touchState = AyuBridgeTouchState()
    /// As `callback`, with a completion (see `AyuBridgeUI.TrackedCallback`).
    var trackedCallback: ((String, [AyuBridgeValue], @escaping @Sendable () -> Void) -> Void)?
    private(set) var contentDescription: String?
    var callback: ((String, [AyuBridgeValue]) -> Void)?
    var textWatcherCallback: ((String, [AyuBridgeValue]) -> Void)?
    private var textWatchers: [TextWatcherRegistration] = []
    private var lastTextValue = ""
    private var tap: UITapGestureRecognizer?
    private var impactFeedback: UIImpactFeedbackGenerator?
    private var selectionFeedback: UISelectionFeedbackGenerator?
    var childContainer: UIView { self.scrollingView.map { $0 as UIView } ?? self }
    var bridgeChildren: [AyuBridgeView] { self.childContainer.subviews.compactMap { $0 as? AyuBridgeView } }

    init(owner: String, className: String, isIndeterminateProgressBar: Bool = false) {
        self.owner = owner; self.className = className
        self.label = ["android.widget.TextView", "android.widget.CheckBox", "android.widget.Switch", AyuBridgeButtonDefaults.className].contains(className) ? AyuBridgeTextLabel() : nil
        self.checkBoxButton = ["android.widget.CheckBox", "android.widget.Switch"].contains(className) ? UIButton(type: .system) : nil
        self.switchControl = className == "android.widget.Switch" ? UISwitch() : nil
        self.seekBar = className == AyuBridgeSeekBar.className ? AyuBridgeSeekBarView() : nil
        self.textField = className == AyuBridgeBoldCursorField.className ? AyuBridgeBoldCursorField() : AyuBridgeView.isEditTextClass(className) ? AyuBridgePlainField() : nil
        self.image = ["android.widget.ImageView", "android.widget.ImageButton", AyuBridgeUI.backupImageViewClass].contains(className) ? UIImageView() : nil
        self.scrollingView = AyuBridgeUI.isScrollViewClass(className) ? UIScrollView() : nil
        self.progressBar = className == "android.widget.ProgressBar" && !isIndeterminateProgressBar ? UIProgressView(progressViewStyle: .bar) : nil
        self.indeterminateProgressBar = className == "android.widget.ProgressBar" && isIndeterminateProgressBar ? UIActivityIndicatorView(style: .medium) : nil
        self.numberPicker = AyuBridgeNumberPicker.isPickerClass(className)
            ? AyuBridgeNumberPickerView(flavor: className == AyuBridgeNumberPicker.telegramClassName ? .telegram : .android) : nil
        super.init(frame: .zero)
        if let numberPicker = self.numberPicker {
            numberPicker.send = { [weak self] callbackID, arguments in self?.callback?(callbackID, arguments) }
            self.addSubview(numberPicker)
        }
        if let seekBar = self.seekBar {
            seekBar.send = { [weak self] callbackID, arguments in self?.callback?(callbackID, arguments) }
            self.addSubview(seekBar)
        }
        if let label = self.label {
            label.numberOfLines = 0
            // `TextAppearance.Material.Small`, the text appearance of a TextView without one: 14sp.
            label.font = .systemFont(ofSize: 14)
            if self.checkBoxButton == nil { self.addSubview(label) }
        }
        if let checkBoxButton = self.checkBoxButton {
            checkBoxButton.contentHorizontalAlignment = .leading
            checkBoxButton.titleLabel?.font = UIFont.systemFont(ofSize: 15)
            checkBoxButton.setTitleColor(.label, for: .normal)
            if let switchControl = self.switchControl {
                // A tap on the text of a `Switch` toggles it too.
                switchControl.addTarget(self, action: #selector(self.switchChanged), for: .valueChanged)
            } else {
                checkBoxButton.setImage(UIImage(systemName: "square"), for: .normal)
                checkBoxButton.setImage(UIImage(systemName: "checkmark.square.fill"), for: .selected)
                (checkBoxButton as AyuBridgeLegacyButtonInsets).setLegacyImageInsets(UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 8))
            }
            checkBoxButton.addTarget(self, action: #selector(self.checkBoxTapped), for: .touchUpInside)
            self.addSubview(checkBoxButton)
            if let switchControl = self.switchControl { self.addSubview(switchControl) }
        }
        if let textField = self.textField {
            textField.borderStyle = .none
            textField.autocorrectionType = .no
            textField.autocapitalizationType = .none
            textField.delegate = self
            textField.addTarget(self, action: #selector(self.textFieldChanged(_:)), for: .editingChanged)
            self.addSubview(textField)
        }
        // Telegram's `BackupImageView` fills its bounds with the image, as its `ImageReceiver` draws it.
        if let image = self.image { image.contentMode = className == AyuBridgeUI.backupImageViewClass ? .scaleAspectFill : .scaleAspectFit; self.addSubview(image) }
        if let scrollingView = self.scrollingView {
            scrollingView.clipsToBounds = true
            scrollingView.delegate = self
            scrollingView.showsHorizontalScrollIndicator = false
            scrollingView.contentInsetAdjustmentBehavior = .never
            scrollingView.bounces = false
            self.addSubview(scrollingView)
        }
        if let progressBar = self.progressBar { self.addSubview(progressBar) }
        if let activityIndicator = self.indeterminateProgressBar {
            activityIndicator.hidesWhenStopped = false
            activityIndicator.startAnimating()
            self.addSubview(activityIndicator)
        }
        if className == AyuBridgeButtonDefaults.className { self.applyButtonDefaults() }
        if className == AyuBridgeWebMembers.className { AyuBridgeWebView.attach(to: self) }
    }
    required init?(coder: NSCoder) { return nil }

    /// Set while a Button still has the background of its style.
    private(set) var buttonBackground: AyuBridgeButtonBackground?
    private var buttonPress: AyuBridgePressRecognizer?
    /// `TextView.setAllCaps`: the text is shown in upper case and read back as it was set.
    private(set) var bridgeAllCaps = false
    var bridgeText: String { self.lastTextValue }

    private func applyButtonDefaults() {
        typealias Defaults = AyuBridgeButtonDefaults
        self.bridgeAllCaps = true
        self.padding = Defaults.padding
        self.bridgeMinimumWidth = Defaults.minimumWidth
        self.bridgeMinimumHeight = Defaults.minimumHeight
        self.members.textMinimumWidth = Defaults.minimumWidth
        self.members.textMinimumHeight = Defaults.minimumHeight
        self.textTypefaceStyle = Defaults.typeface.packed
        self.label?.font = Defaults.typeface.font(size: Defaults.textSize)
        self.label?.textColor = Defaults.textColor
        if let gravity = try? AyuBridgeViewGravity(.integer(Defaults.gravity)) {
            self.gravity = gravity
            self.label?.bridgeGravity = gravity
        }
        self.setBridgeClickable(true)
        let background = AyuBridgeButtonBackground()
        self.layer.insertSublayer(background.layer, at: 0)
        self.buttonBackground = background
        let press = AyuBridgePressRecognizer()
        press.onChange = { [weak self] pressed in
            guard let self else { return }
            self.buttonBackground?.setPressed(pressed && self.bridgeEnabled && self.bridgeClickable)
        }
        self.addGestureRecognizer(press)
        self.buttonPress = press
    }

    /// `AndroidUtilities.shakeView`: `translationX = 4x(1 - x) * sin(4 * pi * x) * 4dp` for 300 ms, x eased as
    /// Android's default interpolator eases it; a running shake is replaced and the translation ends at zero.
    static func shakeOffsets(steps: Int = 36) -> [CGFloat] {
        (0...steps).map { index in
            let time = Double(index) / Double(steps)
            let x = cos((time + 1) * Double.pi) / 2 + 0.5
            return CGFloat(4 * x * (1 - x) * sin(4 * x * Double.pi) * 4)
        }
    }

    @MainActor func shake() {
        self.translationX = 0
        self.updateTransform()
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = Self.shakeOffsets()
        animation.duration = 0.3
        animation.calculationMode = .linear
        animation.isAdditive = true
        self.layer.add(animation, forKey: "ayu.shake")
    }

    // MARK: StateListDrawable background

    private var backgroundStates: [(spec: [Int64], method: String, arguments: [AyuBridgeValue])]?
    private var applyBackgroundState: ((String, [AyuBridgeValue]) -> Void)?
    private var statePress: AyuBridgePressRecognizer?
    private var statePressed = false
    private var isApplyingBackgroundState = false

    /// The drawable state Android matches a state list against.
    var bridgeDrawableState: Set<Int64> {
        var states: Set<Int64> = [16_842_909]
        if self.bridgeEnabled { states.insert(16_842_910) }
        if self.statePressed { states.insert(16_842_919) }
        if self.bridgeSelected { states.insert(16_842_913) }
        if self.bridgeChecked { states.insert(16_842_912) }
        if self.textInput?.isFirstResponder == true { states.insert(16_842_908) }
        return states
    }

    @MainActor func setBackgroundStates(_ entries: [AyuBridgeValue], apply: @escaping (String, [AyuBridgeValue]) -> Void) {
        self.backgroundStates = entries.compactMap { entry in
            guard let fields = entry.object, let spec = fields["spec"]?.array?.compactMap(\.integer) else { return nil }
            if let color = fields["color"] { return (spec, "setBackgroundColor", [color]) }
            return fields["style"].map { (spec, "setBackgroundStyle", [$0]) }
        }
        self.applyBackgroundState = apply
        if self.statePress == nil {
            let press = AyuBridgePressRecognizer()
            press.onChange = { [weak self] pressed in
                guard let self else { return }
                // Only a clickable or long-clickable enabled view is ever pressed.
                let accepted = pressed && self.bridgeEnabled && (self.bridgeClickable || self.members.longClickable)
                if accepted != self.statePressed { self.statePressed = accepted; self.refreshBackgroundState() }
            }
            self.addGestureRecognizer(press)
            self.statePress = press
        }
        self.refreshBackgroundState()
    }

    /// A plain background replaces the state list.
    @MainActor func forgetBackgroundStates() {
        guard !self.isApplyingBackgroundState, self.backgroundStates != nil else { return }
        self.backgroundStates = nil
        self.applyBackgroundState = nil
        self.statePressed = false
        if let press = self.statePress { self.removeGestureRecognizer(press); self.statePress = nil }
    }

    /// Shows the first entry whose spec the view's state matches; none draws nothing, as on Android.
    @MainActor func refreshBackgroundState() {
        guard let entries = self.backgroundStates, let apply = self.applyBackgroundState else { return }
        let states = self.bridgeDrawableState
        self.isApplyingBackgroundState = true
        defer { self.isApplyingBackgroundState = false }
        if let entry = entries.first(where: { AyuBridgeDrawables.stateSpec($0.spec, matches: states) }) {
            apply(entry.method, entry.arguments)
        } else {
            apply("clearBackground", [])
        }
    }

    /// Any background a plugin sets, also none, replaces the one of the Button style.
    @MainActor func removeButtonBackground() {
        self.buttonBackground?.layer.removeFromSuperlayer()
        self.buttonBackground = nil
        if let press = self.buttonPress { self.removeGestureRecognizer(press); self.buttonPress = nil }
    }

    @MainActor func setBridgeAllCaps(_ caps: Bool) {
        guard caps != self.bridgeAllCaps else { return }
        self.bridgeAllCaps = caps
        self.label?.text = self.displayedText(self.lastTextValue)
        self.invalidateBridgeLayout()
    }

    private func displayedText(_ text: String) -> String {
        self.bridgeAllCaps ? text.uppercased(with: Locale.current) : text
    }

    /// `Editable.replace(start, end, text)` on the text of a field, in UTF-16 offsets (nil is the end of the text).
    /// The selection moves as Android's does and the watchers hear the edit; `depth` counts the edits made
    /// from inside a watcher that led to this one.
    @MainActor func replaceInputText(start: Int?, end: Int?, with text: String, depth: Int) throws {
        guard let field = self.textInput else { throw AyuBridgeFailure.unsupported("Editable of a view that takes no text") }
        let current = self.inputText as NSString
        let from = start ?? current.length, to = end ?? current.length
        guard from >= 0, from <= to, to <= current.length else {
            throw AyuBridgeFailure("invalid_arguments", "Text range is outside the text")
        }
        let result = current.replacingCharacters(in: NSRange(location: from, length: to - from), with: text)
        guard result.utf8.count <= AyuBridgeTextSpans.textByteLimit else { throw AyuBridgeFailure("resource_limit", "EditText text is too long") }
        let inserted = (text as NSString).length
        func moved(_ offset: Int) -> Int {
            if offset < from || (offset == from && from < to) { return offset }
            return offset >= to ? offset + inserted - (to - from) : from + inserted
        }
        let selection = field.selectedTextRange.map {
            (field.offset(from: field.beginningOfDocument, to: $0.start), field.offset(from: field.beginningOfDocument, to: $0.end))
        }
        let runs = self.members.fieldRuns(self, replacing: NSRange(location: from, length: to - from), with: text)
        self.setTextValue(result, notifyTextWatchers: true, depth: depth)
        if let runs { self.members.putFieldRuns(runs, self) }
        if let selection, let first = field.position(from: field.beginningOfDocument, offset: moved(selection.0)),
           let last = field.position(from: field.beginningOfDocument, offset: moved(selection.1)) {
            field.selectedTextRange = field.textRange(from: first, to: last)
        }
    }

    @MainActor func setTextValue(_ text: String, notifyTextWatchers: Bool, depth: Int = 0) {
        let previous = self.lastTextValue
        if self.textField != nil, self.textView == nil, self.inputLineMode == .unspecified, text.contains(where: \.isNewline) {
            // A field nobody made single-line keeps the lines of a text set on it, as Android's default `EditText` does.
            self.inputLineMode = .multiple
            self.makeMultiline()
        }
        self.lastTextValue = text
        self.label?.text = self.displayedText(text)
        self.textField?.text = text
        self.textView?.text = text
        if self.textView != nil { self.invalidateBridgeLayout() }
        self.checkBoxButton?.setTitle(text, for: .normal)
        self.checkBoxButton?.accessibilityLabel = text
        if notifyTextWatchers { self.notifyTextWatchers(from: previous, to: text, depth: depth) }
    }

    @MainActor func setBridgeImage(_ image: UIImage?) {
        self.bridgeOriginalImage = image
        self.updateBridgeImage()
    }

    @MainActor func setBridgeColorFilter(_ filter: AyuBridgePorterDuff.Filter?) {
        guard filter != self.bridgeColorFilter else { return }
        self.bridgeColorFilter = filter
        self.updateBridgeImage()
    }

    @MainActor private func updateBridgeImage() {
        guard let imageView = self.image else { return }
        guard let filter = self.bridgeColorFilter else {
            imageView.image = self.bridgeOriginalImage
            imageView.tintColor = nil
            return
        }
        let bits = UInt32(truncatingIfNeeded: filter.color)
        let tint = UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                           blue: CGFloat(bits & 255) / 255, alpha: CGFloat(bits >> 24) / 255)
        if filter.usesTemplate {
            imageView.tintColor = tint
            imageView.image = self.bridgeOriginalImage?.withRenderingMode(.alwaysTemplate)
            return
        }
        imageView.tintColor = nil
        guard let original = self.bridgeOriginalImage else { imageView.image = nil; return }
        let blend: CGBlendMode
        switch filter.mode {
        case .sourceOver: blend = .normal
        case .sourceIn: blend = .sourceIn
        case .sourceAtop: blend = .sourceAtop
        case .destinationOut: blend = .destinationOut
        case .darken: blend = .darken
        case .clear: blend = .clear
        case .multiply:
            imageView.image = Self.modulatedImage(original, color: bits)
            return
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = original.scale
        format.preferredRange = .standard
        let bounds = CGRect(origin: .zero, size: original.size)
        imageView.image = UIGraphicsImageRenderer(size: original.size, format: format).image { renderer in
            let context = renderer.cgContext
            // Rasterize template assets and symbols as their original pixels. Never accumulate tints.
            original.withRenderingMode(.alwaysOriginal).draw(in: bounds)
            context.setFillColor(tint.cgColor)
            if blend == .clear { context.clear(bounds); return }
            context.setBlendMode(blend)
            context.fill(bounds)
        }.withRenderingMode(.alwaysOriginal)
    }

    @MainActor private static func modulatedImage(_ image: UIImage, color: UInt32) -> UIImage? {
        let width = Int((image.size.width * image.scale).rounded()), height = Int((image.size.height * image.scale).rounded())
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: image.scale, y: -image.scale)
        UIGraphicsPushContext(context)
        image.withRenderingMode(.alwaysOriginal).draw(in: CGRect(origin: .zero, size: image.size))
        UIGraphicsPopContext()
        AyuBridgePorterDuff.modulate(UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4), color: color)
        guard let result = context.makeImage() else { return nil }
        return UIImage(cgImage: result, scale: image.scale, orientation: .up).withRenderingMode(.alwaysOriginal)
    }

    @MainActor func addTextWatcher(handle: String, callbacks: [String: String]) {
        self.textWatchers.append(TextWatcherRegistration(handle: handle, callbacks: callbacks))
    }

    @MainActor func removeTextWatcher(handle: String) {
        guard let index = self.textWatchers.firstIndex(where: { $0.handle == handle }) else { return }
        self.textWatchers.remove(at: index)
    }

    @MainActor func clearTextWatchers() { self.textWatchers.removeAll(keepingCapacity: false) }

    @MainActor func setContentDescription(_ description: String?) {
        self.contentDescription = description
        if let label = self.label {
            label.accessibilityLabel = description
        } else if let textField = self.textField {
            self.textView?.accessibilityLabel = description
            textField.accessibilityLabel = description
        } else if let image = self.image {
            image.accessibilityLabel = description
        } else {
            self.accessibilityLabel = description
            self.isAccessibilityElement = description != nil
        }
        self.checkBoxButton?.accessibilityLabel = description ?? self.label?.text
    }

    // MARK: Input filters

    /// The callback of the SDK's filter chain while the field has `InputFilter`s. A filter is Python and main
    /// never waits for Python, so a typed edit is held back, sent there, and applied as the filters leave it.
    private(set) var editFilterCallback: String?
    private var heldEdits: [(source: String, offset: Int, length: Int)] = []
    private var awaitedEdit: (sequence: Int, start: Int, end: Int, since: Date)?
    private var editSequence = 0

    @MainActor func setEditFilter(callback: String?) {
        self.editFilterCallback = callback
        self.heldEdits.removeAll()
        self.awaitedEdit = nil
        guard callback != nil else { return }
        // Filters see whole insertions: nothing corrects the text behind them.
        self.textField?.autocorrectionType = .no
        self.textField?.spellCheckingType = .no
        self.textView?.autocorrectionType = .no
        self.textView?.spellCheckingType = .no
    }

    @MainActor private func caretOffset(_ field: UIView & UITextInput) -> Int {
        field.selectedTextRange.map { field.offset(from: field.beginningOfDocument, to: $0.start) } ?? (self.inputText as NSString).length
    }

    /// Holds a typed edit back for the filters. An edit typed while another is with them is kept relative
    /// to the caret, where it lands once that one is applied.
    @MainActor func holdEdit(_ range: NSRange, _ source: String) {
        guard let field = self.textInput else { return }
        if let awaited = self.awaitedEdit, Date().timeIntervalSince(awaited.since) > 2 {
            // The filters never answered (their callback is gone or ran out of time): that edit is lost, the field is not.
            self.awaitedEdit = nil
            if !self.heldEdits.isEmpty { self.heldEdits.removeFirst() }
        }
        guard self.heldEdits.count < 64 else { return }
        self.heldEdits.append((source, range.location - self.caretOffset(field), range.length))
        self.sendHeldEdit()
    }

    @MainActor private func sendHeldEdit() {
        guard self.awaitedEdit == nil, let edit = self.heldEdits.first, let callback = self.editFilterCallback,
              let field = self.textInput else { return }
        let text = self.inputText, length = (text as NSString).length
        let start = min(max(self.caretOffset(field) + edit.offset, 0), length), end = min(start + edit.length, length)
        self.editSequence += 1
        self.awaitedEdit = (self.editSequence, start, end, Date())
        self.callback?(callback, [.integer(Int64(self.editSequence)), .string(text), .string(edit.source), .integer(Int64(start)), .integer(Int64(end))])
    }

    /// The filters' answer for the edit `sequence`: the text that replaces its range, or nil to drop it.
    /// False for an edit that is no longer awaited.
    @MainActor func commitHeldEdit(sequence: Int, text: String?) throws -> Bool {
        guard let awaited = self.awaitedEdit, awaited.sequence == sequence else { return false }
        self.awaitedEdit = nil
        if !self.heldEdits.isEmpty { self.heldEdits.removeFirst() }
        defer { self.sendHeldEdit() }
        guard let text, let field = self.textInput else { return true }
        try self.replaceInputText(start: awaited.start, end: awaited.end, with: text, depth: 0)
        if let caret = field.position(from: field.beginningOfDocument, offset: awaited.start + (text as NSString).length) {
            field.selectedTextRange = field.textRange(from: caret, to: caret)
        }
        return true
    }

    /// A field with filters gives composition up: marked text goes to the filters as an ordinary insertion.
    @MainActor static func holdsMarkedText(_ text: String?, in input: UIView & UITextInput) -> Bool {
        guard let owner = input.superview as? AyuBridgeView, owner.editFilterCallback != nil else { return false }
        let range = input.selectedTextRange.map { selected in
            NSRange(location: input.offset(from: input.beginningOfDocument, to: selected.start), length: input.offset(from: selected.start, to: selected.end))
        } ?? NSRange(location: (owner.inputText as NSString).length, length: 0)
        if let text, !text.isEmpty { owner.holdEdit(range, text) }
        return true
    }

    /// A number field keeps the digits of what is typed or pasted, as `DigitsKeyListener` filters it.
    var takesDigitsOnly = false

    var scrollPosition: (x: Int64, y: Int64) {
        guard let scroll = self.scrollingView else { return (0, 0) }
        let vertical = self.className == "android.widget.ScrollView"
        let offset = vertical ? scroll.contentOffset.y : scroll.contentOffset.x
        let value = offset.isFinite ? Int64(min(CGFloat(Int32.max), max(0, offset))) : 0
        return vertical ? (0, value) : (value, 0)
    }

    func setScrollListener(_ callback: String?) {
        self.scrollListener = callback
        self.lastScrollPosition = self.scrollPosition
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        self.scrollChanged?(self)
        guard scrollView === self.scrollingView, self.scrollListener != nil, !self.scrollEventPending else { return }
        self.scrollEventPending = true
        DispatchQueue.main.async { [weak self] in self?.deliverScrollChange() }
    }

    /// At most one delivery per view in flight. A slow listener gets the latest offset when it finishes.
    private func deliverScrollChange() {
        let old = self.lastScrollPosition, current = self.scrollPosition
        guard let id = self.scrollListener, old != current else { self.scrollEventPending = false; return }
        self.lastScrollPosition = current
        let args: [AyuBridgeValue] = [.integer(current.x), .integer(current.y), .integer(old.x), .integer(old.y)]
        guard let tracked = self.trackedCallback else {
            self.scrollEventPending = false
            self.callback?(id, args)
            return
        }
        tracked(id, args) { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.deliverScrollChange() }
        }
    }

    @MainActor func applyReadOnly() {
        self.textView?.isEditable = self.bridgeEnabled && !self.bridgeReadOnly
        self.textField?.inputView = self.bridgeReadOnly ? UIView() : nil
        if self.textField?.isFirstResponder == true { self.textField?.reloadInputViews() }
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        if self.bridgeReadOnly { return false }
        self.members.prepareTyping(self)
        if self.editFilterCallback != nil { self.holdEdit(range, string); return false }
        if self.takesDigitsOnly, !string.unicodeScalars.allSatisfy({ (48...57).contains($0.value) }) {
            let digits = String(string.unicodeScalars.filter { (48...57).contains($0.value) })
            if !digits.isEmpty, (try? self.replaceInputText(start: range.location, end: range.location + range.length, with: digits, depth: 0)) != nil,
               let caret = textField.position(from: textField.beginningOfDocument, offset: range.location + digits.utf16.count) {
                textField.selectedTextRange = textField.textRange(from: caret, to: caret)
            }
            return false
        }
        guard let swiftRange = Range(range, in: textField.text ?? "") else { return false }
        let candidate = (textField.text ?? "").replacingCharacters(in: swiftRange, with: string)
        return candidate.utf8.count <= AyuBridgeTextSpans.textByteLimit
    }

    @objc private func textFieldChanged(_ sender: UITextField) {
        let newText = sender.text ?? ""
        let previous = self.lastTextValue
        self.lastTextValue = newText
        self.notifyTextWatchers(from: previous, to: newText)
    }

    // MARK: Multi-line editor

    @MainActor func updateInputLineMode(_ method: String, _ arguments: [AyuBridgeValue]) {
        guard self.textField != nil,
              let mode = AyuBridgeInputLineMode.after(method, arguments, current: self.inputLineMode) else { return }
        self.inputLineMode = mode
        if mode == .multiple { self.makeMultiline() }
    }

    /// Replaces the single-line field on screen by a text view with the same text and settings.
    @MainActor private func makeMultiline() {
        guard self.textView == nil, let field = self.textField else { return }
        let editor = AyuBridgeMultilineInput()
        editor.font = field.font
        editor.textColor = field.textColor
        editor.textAlignment = field.textAlignment
        editor.text = field.text
        if self.members.fieldSpanBase != nil, let runs = field.attributedText { editor.attributedText = runs }
        editor.isEditable = field.isEnabled && !self.bridgeReadOnly
        editor.isSelectable = field.isEnabled
        editor.autocorrectionType = field.autocorrectionType
        editor.spellCheckingType = field.spellCheckingType
        editor.accessibilityLabel = field.accessibilityLabel
        editor.setPlaceholder(field.attributedPlaceholder?.string, color: self.hintColor)
        if let bold = field as? AyuBridgeBoldCursorField {
            editor.caretSource = bold
            bold.multilineEditor = editor
        } else {
            editor.tintColor = field.tintColor
            editor.returnKeyType = field.returnKeyType
        }
        editor.delegate = self
        let focused = field.isFirstResponder
        field.removeFromSuperview()
        self.addSubview(editor)
        self.textView = editor
        if focused { _ = editor.becomeFirstResponder() }
        self.invalidateBridgeLayout()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if self.bridgeReadOnly { return false }
        self.members.prepareTyping(self)
        if self.editFilterCallback != nil { self.holdEdit(range, text); return false }
        guard let swiftRange = Range(range, in: textView.text ?? "") else { return false }
        return (textView.text ?? "").replacingCharacters(in: swiftRange, with: text).utf8.count <= AyuBridgeTextSpans.textByteLimit
    }

    func textViewDidChange(_ textView: UITextView) {
        let newText = textView.text ?? ""
        let previous = self.lastTextValue
        self.lastTextValue = newText
        self.textView?.textChanged()
        // The editor grows and shrinks with its lines.
        self.invalidateBridgeLayout()
        self.notifyTextWatchers(from: previous, to: newText)
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        if self.members.observesEditing { self.membersEditingBegan() }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if self.members.observesEditing { self.membersEditingEnded() }
    }

    @MainActor private func notifyTextWatchers(from oldText: String, to newText: String, depth: Int = 0) {
        guard oldText != newText else { return }
        // A delivery carries the text up to 64 KiB. Over that it carries null and the SDK reads the field when the
        // watcher asks for the text; the offsets and counts are sent either way.
        let carried: (String) -> AyuBridgeValue = { $0.utf8.count <= 65_536 ? .string($0) : .null }
        // Compare Unicode scalars, then report Java's UTF-16 offsets. Comparing
        // raw UTF-16 units could put the edit boundary between a surrogate pair
        // when one supplementary character is replaced by another.
        let oldScalars = Array(oldText.unicodeScalars)
        let newScalars = Array(newText.unicodeScalars)
        var prefix = 0
        while prefix < oldScalars.count && prefix < newScalars.count && oldScalars[prefix] == newScalars[prefix] { prefix += 1 }
        var suffix = 0
        let suffixLimit = min(oldScalars.count - prefix, newScalars.count - prefix)
        while suffix < suffixLimit && oldScalars[oldScalars.count - suffix - 1] == newScalars[newScalars.count - suffix - 1] { suffix += 1 }
        let prefixUnits = oldScalars[..<prefix].reduce(into: 0) { count, scalar in
            count += scalar.value > 0xFFFF ? 2 : 1
        }
        let oldSuffixUnits = oldScalars.suffix(suffix).reduce(into: 0) { count, scalar in
            count += scalar.value > 0xFFFF ? 2 : 1
        }
        let newSuffixUnits = newScalars.suffix(suffix).reduce(into: 0) { count, scalar in
            count += scalar.value > 0xFFFF ? 2 : 1
        }
        let oldUnitCount = oldText.utf16.count
        let newUnitCount = newText.utf16.count
        let removed = oldUnitCount - prefixUnits - oldSuffixUnits
        let inserted = newUnitCount - prefixUnits - newSuffixUnits
        let beforeArguments: [AyuBridgeValue] = [carried(oldText), .integer(Int64(prefixUnits)), .integer(Int64(removed)), .integer(Int64(inserted)), .integer(Int64(depth))]
        let changedArguments: [AyuBridgeValue] = [carried(newText), .integer(Int64(prefixUnits)), .integer(Int64(removed)), .integer(Int64(inserted)), .integer(Int64(depth))]
        let watchers = self.textWatchers
        // Android dispatches each phase to every registered watcher before it
        // advances to the next phase.
        for (method, arguments) in [("beforeTextChanged", beforeArguments), ("onTextChanged", changedArguments), ("afterTextChanged", [carried(newText), .integer(Int64(depth))])] {
            for watcher in watchers {
                if let callback = watcher.callbacks[method] { self.textWatcherCallback?(callback, arguments) }
            }
        }
    }

    @MainActor func setHint(_ text: String) {
        guard let field = self.textField else { return }
        field.attributedPlaceholder = NSAttributedString(string: text, attributes: [.foregroundColor: self.hintColor])
        self.textView?.setPlaceholder(text, color: self.hintColor)
    }
    @MainActor func setHintColor(_ color: UIColor) {
        self.hintColor = color
        guard let field = self.textField, let text = field.attributedPlaceholder?.string else { return }
        field.attributedPlaceholder = NSAttributedString(string: text, attributes: [.foregroundColor: color])
        self.textView?.setPlaceholder(text, color: color)
    }

    /// The Android default pivot is the current center of the view. An
    /// explicitly supplied pivot is a local-coordinate value and is allowed
    /// outside the bounds; changing it must not move the UIView's layout-owned
    /// frame or anchor point.
    @MainActor var effectivePivot: CGPoint {
        let defaultX = self.bounds.width.isFinite ? self.bounds.width / 2 : 0
        let defaultY = self.bounds.height.isFinite ? self.bounds.height / 2 : 0
        return CGPoint(x: self.pivotX ?? defaultX, y: self.pivotY ?? defaultY)
    }

    private static func finite(_ transform: CATransform3D) -> Bool {
        [transform.m11, transform.m12, transform.m13, transform.m14,
         transform.m21, transform.m22, transform.m23, transform.m24,
         transform.m31, transform.m32, transform.m33, transform.m34,
         transform.m41, transform.m42, transform.m43, transform.m44].allSatisfy(\.isFinite)
    }

    private static func unit(_ value: CGFloat) -> CGFloat {
        min(1, max(-1, value))
    }

    @MainActor private func nativeTransform() -> CATransform3D {
        let pivot = self.effectivePivot
        let center = CGPoint(x: self.bounds.width / 2, y: self.bounds.height / 2)
        let pivotOffsetX = pivot.x - center.x
        let pivotOffsetY = pivot.y - center.y

        let distance = self.cameraDistance.isFinite && self.cameraDistance > 0
            ? self.cameraDistance : 10_000
        let scaleX = self.scaleX.isFinite ? self.scaleX : 1
        let scaleY = self.scaleY.isFinite ? self.scaleY : 1
        let rotation = self.bridgeRotation.isFinite ? self.bridgeRotation : 0
        let rotationX = self.bridgeRotationX.isFinite ? self.bridgeRotationX : 0
        let rotationY = self.bridgeRotationY.isFinite ? self.bridgeRotationY : 0

        // CATransform3DTranslate/Scale/Rotate prepend their operation. Build
        // T(-p) * Ry * Rx * Rz * S * T(p) * perspective, then append the
        // screen-space translation so rotation/scale do not rotate it.
        var transform = CATransform3DIdentity
        transform.m34 = -1 / distance
        transform = CATransform3DTranslate(transform, pivotOffsetX, pivotOffsetY, 0)
        transform = CATransform3DScale(transform, scaleX, scaleY, 1)
        transform = CATransform3DRotate(transform, rotation * .pi / 180, 0, 0, 1)
        transform = CATransform3DRotate(transform, rotationX * .pi / 180, 1, 0, 0)
        transform = CATransform3DRotate(transform, rotationY * .pi / 180, 0, 1, 0)
        transform = CATransform3DTranslate(transform, -pivotOffsetX, -pivotOffsetY, 0)
        transform = CATransform3DConcat(
            transform,
            CATransform3DMakeTranslation(self.translationX, self.translationY, 0)
        )
        return transform
    }

    @MainActor func updateTransform() {
        self.presentationTransformOverride = nil
        self.presentationTransformPivotOffset = nil
        self.layer.transform = self.nativeTransform()
    }

    /// Reapply the current transform without discarding a one-time
    /// presentation snapshot. This is used by alpha-only animator replacement
    /// and layout passes so that a canceled 3D transform is not reconstructed
    /// from an approximate matrix decomposition.
    @MainActor func updateTransformPreservingOverride() {
        if let transform = self.presentationTransformOverride,
           let oldPivotOffset = self.presentationTransformPivotOffset {
            let pivot = self.effectivePivot
            let center = CGPoint(x: self.bounds.width / 2, y: self.bounds.height / 2)
            let newPivotOffset = CGPoint(x: pivot.x - center.x, y: pivot.y - center.y)
            if oldPivotOffset != newPivotOffset {
                // Rebase the captured transform from the old center-relative
                // pivot to the new one. Translation commutes with the
                // screen-space translation, so this retains the exact sampled
                // matrix while following an explicit pivot across resize.
                let delta = CGPoint(x: oldPivotOffset.x - newPivotOffset.x,
                                    y: oldPivotOffset.y - newPivotOffset.y)
                let inverseDelta = CGPoint(x: -delta.x, y: -delta.y)
                let rebased = CATransform3DConcat(
                    CATransform3DConcat(
                        CATransform3DMakeTranslation(delta.x, delta.y, 0),
                        transform
                    ),
                    CATransform3DMakeTranslation(inverseDelta.x, inverseDelta.y, 0)
                )
                self.presentationTransformOverride = rebased
                self.presentationTransformPivotOffset = newPivotOffset
            }
        }
        self.layer.transform = self.presentationTransformOverride ?? self.nativeTransform()
    }

    /// Reconcile model properties with a one-time presentation-layer snapshot
    /// before an animator is canceled or replaced. The matrix is retained on
    /// the layer exactly, while the scalar fields are decomposed for future
    /// getters/setters. Interpolated matrices can contain a small amount of
    /// shear, so the decomposition is intentionally best-effort; preserving
    /// the raw matrix is what guarantees no visual jump at cancellation.
    @MainActor func adoptPresentationTransform(_ transform: CATransform3D) {
        guard Self.finite(transform) else { return }

        let pivot = self.effectivePivot
        let center = CGPoint(x: self.bounds.width / 2, y: self.bounds.height / 2)
        let pivotOffsetX = pivot.x - center.x
        let pivotOffsetY = pivot.y - center.y

        let scaleXMagnitude = sqrt(transform.m11 * transform.m11 + transform.m21 * transform.m21 + transform.m31 * transform.m31)
        let scaleYMagnitude = sqrt(transform.m12 * transform.m12 + transform.m22 * transform.m22 + transform.m32 * transform.m32)
        let scaleZMagnitude = sqrt(transform.m13 * transform.m13 + transform.m23 * transform.m23 + transform.m33 * transform.m33)
        let epsilon = CGFloat.ulpOfOne.squareRoot()

        if scaleXMagnitude.isFinite, scaleYMagnitude.isFinite, scaleZMagnitude.isFinite,
           scaleXMagnitude >= 0, scaleYMagnitude >= 0, scaleZMagnitude > epsilon {
            self.scaleX = scaleXMagnitude == 0 ? 0 : (self.scaleX < 0 ? -scaleXMagnitude : scaleXMagnitude)
            self.scaleY = scaleYMagnitude == 0 ? 0 : (self.scaleY < 0 ? -scaleYMagnitude : scaleYMagnitude)

            let normalizedM12 = transform.m21 / max(scaleXMagnitude, epsilon)
            let normalizedM22 = transform.m22 / max(scaleYMagnitude, epsilon)
            let normalizedM13 = transform.m13 / scaleZMagnitude
            let normalizedM33 = transform.m33 / scaleZMagnitude

            // The upper-left block follows Ry * Rx * Rz * S. These equations
            // recover that Euler order without touching the anchorPoint.
            self.bridgeRotationX = asin(Self.unit(transform.m23 / scaleZMagnitude)) * 180 / .pi
            self.bridgeRotationY = atan2(-normalizedM13, normalizedM33) * 180 / .pi
            self.bridgeRotation = atan2(-normalizedM12, normalizedM22) * 180 / .pi

            // Recover translation after removing the affine displacement
            // contributed by the center-relative pivot. This is best-effort
            // for projective presentation matrices; the raw matrix remains the
            // authoritative visual state until the next explicit transform.
            self.translationX = transform.m41 - pivotOffsetX
                + transform.m11 * pivotOffsetX + transform.m21 * pivotOffsetY
            self.translationY = transform.m42 - pivotOffsetY
                + transform.m12 * pivotOffsetX + transform.m22 * pivotOffsetY

        }

        // Use the presentation matrix itself for the hand-off frame. The next
        // explicit transform mutation rebuilds it from the reconciled fields;
        // an alpha-only update or a layout pass keeps this exact matrix.
        self.presentationTransformOverride = transform
        self.presentationTransformPivotOffset = CGPoint(x: pivot.x - center.x, y: pivot.y - center.y)
        self.layer.transform = transform
    }

    @MainActor func updatePivot() {
        // Do not change anchorPoint or frame: the parent remains the sole
        // owner of layout geometry. Rebuilding from bounds keeps the default
        // center pivot correct after a resize and preserves outside pivots.
        self.setNeedsLayout()
        self.updateTransform()
    }

    @MainActor func updateBackgroundStyle() {
        if self.backgroundShape == 1 {
            self.backgroundColor = nil
            self.layer.cornerRadius = 0
            self.layer.borderWidth = 0
            self.layer.borderColor = nil
            let shape: CAShapeLayer
            if let existing = self.ovalBackgroundLayer {
                shape = existing
            } else {
                shape = CAShapeLayer()
                self.layer.insertSublayer(shape, at: 0)
                self.ovalBackgroundLayer = shape
            }
            shape.frame = self.bounds
            let maximumInset = max(0, min(shape.bounds.width, shape.bounds.height) / 2)
            let strokeInset = min(max(0, self.backgroundStrokeWidth / 2), maximumInset)
            shape.path = UIBezierPath(ovalIn: shape.bounds.insetBy(dx: strokeInset, dy: strokeInset)).cgPath
            shape.fillColor = self.bridgeBackgroundColor.cgColor
            shape.strokeColor = self.backgroundStrokeWidth > 0 ? self.backgroundStrokeColor : nil
            shape.lineWidth = self.backgroundStrokeWidth
        } else {
            self.ovalBackgroundLayer?.removeFromSuperlayer()
            self.ovalBackgroundLayer = nil
            self.backgroundColor = self.bridgeBackgroundColor
            self.layer.cornerRadius = max(0, self.backgroundCornerRadius)
            self.layer.borderWidth = self.backgroundStrokeWidth
            self.layer.borderColor = self.backgroundStrokeWidth > 0 ? self.backgroundStrokeColor : nil
        }
        self.updateClipOutline()
    }

    @MainActor func updateClipOutline() {
        guard self.bridgeClipToOutline, self.bridgeOutlineProviderIsBackground, self.bridgeHasOutline else {
            if let mask = self.clipOutlineMask, self.layer.mask === mask {
                self.layer.mask = nil
            }
            self.clipOutlineMask = nil
            return
        }
        let mask: CAShapeLayer
        if let existing = self.clipOutlineMask {
            mask = existing
        } else {
            mask = CAShapeLayer()
            self.clipOutlineMask = mask
            self.layer.mask = mask
        }
        let bounds = CGRect(origin: .zero, size: self.bounds.size)
        mask.frame = bounds
        if self.backgroundShape == 1 {
            mask.path = UIBezierPath(ovalIn: bounds).cgPath
        } else {
            let radius = min(max(0, self.backgroundCornerRadius), min(bounds.width, bounds.height) / 2)
            mask.path = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        }
    }

    @MainActor func updateRecognizers() {
        if self.clickCallback != nil && self.tap == nil {
            let tap = UITapGestureRecognizer(target: self, action: #selector(self.clicked))
            tap.cancelsTouchesInView = false
            tap.isEnabled = self.bridgeEnabled && self.bridgeClickable
            self.addGestureRecognizer(tap); self.tap = tap
        } else if self.clickCallback == nil, let tap = self.tap {
            self.removeGestureRecognizer(tap); self.tap = nil
        } else {
            self.tap?.isEnabled = self.bridgeEnabled && self.bridgeClickable
        }
    }
    @MainActor func setBridgeClickable(_ clickable: Bool) {
        self.bridgeClickable = clickable
        self.tap?.isEnabled = self.bridgeEnabled && clickable
    }
    @MainActor func setBridgeEnabled(_ enabled: Bool) {
        self.bridgeEnabled = enabled
        self.refreshBackgroundState()
        self.textField?.isEnabled = enabled
        self.textView?.isEditable = enabled && !self.bridgeReadOnly
        self.textView?.isSelectable = enabled
        self.checkBoxButton?.isEnabled = enabled
        self.switchControl?.isEnabled = enabled
        self.seekBar?.isEnabled = enabled
        self.numberPicker?.isUserInteractionEnabled = enabled
        self.tap?.isEnabled = enabled && self.bridgeClickable
    }
    @MainActor func setBridgeChecked(_ checked: Bool, notify: Bool) {
        guard self.bridgeChecked != checked else { return }
        self.bridgeChecked = checked
        self.refreshBackgroundState()
        self.checkBoxButton?.isSelected = checked
        self.switchControl?.setOn(checked, animated: self.window != nil)
        self.checkBoxButton?.accessibilityValue = checked ? "Checked" : "Not checked"
        if notify, let callbackID = self.checkedChangeCallbackID {
            self.callback?(callbackID, [.bool(checked)])
        }
    }
    @MainActor func performBridgeHapticFeedback(_ feedback: Int64) {
        switch feedback {
        case 0:
            let generator = self.impactFeedback ?? UIImpactFeedbackGenerator(style: .medium)
            self.impactFeedback = generator
            generator.impactOccurred()
            generator.prepare()
        case 4:
            let generator = self.selectionFeedback ?? UISelectionFeedbackGenerator()
            self.selectionFeedback = generator
            generator.selectionChanged()
            generator.prepare()
        default:
            break
        }
    }
    @objc private func switchChanged() {
        guard let switchControl = self.switchControl else { return }
        self.setBridgeChecked(switchControl.isOn, notify: true)
    }
    @objc private func checkBoxTapped() {
        guard self.bridgeEnabled else { return }
        self.setBridgeChecked(!self.bridgeChecked, notify: true)
    }
    @objc private func clicked() { if self.bridgeEnabled && self.bridgeClickable, let id = self.clickCallback { self.callback?(id, []) } }
    private func touch(_ touches: Set<UITouch>, action: Int) { AyuBridgeTouch.deliver(touches, action: action, to: self) }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if self.window != nil, self.touchCallback != nil { AyuBridgeTouch.prepareAncestors(of: self) }
    }
    /// Android offers a touch to the views behind a view that does not handle it (a passive overlay, a layout
    /// without listeners); UIKit stops at the front view it finds. A view is a target here only when it listens.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if hit === self, self.touchCallback == nil, !self.bridgeClickable, (self.gestureRecognizers ?? []).isEmpty { return nil }
        return hit
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesBegan(touches, with: event); self.touch(touches, action: 0) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesMoved(touches, with: event); self.touch(touches, action: 2) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesEnded(touches, with: event); self.touch(touches, action: 1) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { super.touchesCancelled(touches, with: event); self.touch(touches, action: 3) }

    /// The Android measured size: the content inside the padding plus the padding. Minimum sizes
    /// (`setMinimumWidth`, `TextView.setMinHeight`...) bound the padded size, so the content sees them reduced.
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let horizontal = self.padding.left + self.padding.right
        let vertical = self.padding.top + self.padding.bottom
        let fit = self.contentSizeThatFits(
            CGSize(width: size.width.isFinite && size.width > 0 ? max(1, size.width - horizontal) : size.width,
                   height: size.height.isFinite && size.height > 0 ? max(1, size.height - vertical) : size.height),
            minimumWidth: max(0, self.bridgeMinimumWidth - horizontal), minimumHeight: max(0, self.bridgeMinimumHeight - vertical),
            textMinimumWidth: max(0, self.members.textMinimumWidth - horizontal),
            textMinimumHeight: self.members.textMinimumHeight.map { max(0, $0 - vertical) })
        return CGSize(width: fit.width + horizontal, height: min(fit.height + vertical, self.members.textMaximumHeight ?? .greatestFiniteMagnitude))
    }

    private func contentSizeThatFits(_ size: CGSize, minimumWidth: CGFloat, minimumHeight: CGFloat,
                                     textMinimumWidth: CGFloat, textMinimumHeight: CGFloat?) -> CGSize {
        if let label = self.label {
            let fit = label.sizeThatFits(size)
            let textHeight = textMinimumHeight ?? CGFloat(self.textLayoutOptions.minimumHeight(lineHeight: Double(label.font.lineHeight)))
            if let switchControl = self.switchControl {
                // The text, a gap and the thumb; a `Switch` given more width keeps its thumb at the end.
                let thumb = switchControl.bounds.size
                return CGSize(width: max(fit.width + 8 + thumb.width, minimumWidth, textMinimumWidth), height: max(fit.height, textHeight, thumb.height, minimumHeight))
            }
            return CGSize(width: max(fit.width, minimumWidth, textMinimumWidth), height: max(max(fit.height, textHeight), minimumHeight))
        }
        if let editor = self.textView {
            let width = size.width.isFinite && size.width > 0 ? size.width : max(editor.sizeThatFits(size).width, minimumWidth, textMinimumWidth)
            let lines = editor.fittingHeight(width: width, minimumLines: self.textLayoutOptions.minimumLines,
                                             maximumLines: self.textLayoutOptions.maximumLines)
            return CGSize(width: max(width, minimumWidth, textMinimumWidth), height: max(36, lines, minimumHeight, textMinimumHeight ?? 0))
        }
        if let textField = self.textField {
            let height = max(AyuBridgeView.isEditTextClass(self.className) ? max(36, textField.sizeThatFits(size).height) : 0, minimumHeight, textMinimumHeight ?? 0)
            let width = size.width.isFinite && size.width > 0 ? size.width : textField.sizeThatFits(size).width
            return CGSize(width: max(width, minimumWidth, textMinimumWidth), height: height)
        }
        if let image = self.image {
            var fit = image.image?.size ?? .zero
            if self.bridgeAdjustViewBounds, fit.width > 0, fit.height > 0 { fit = self.adjustedImageSize(fit, available: size) }
            return CGSize(width: max(fit.width, minimumWidth), height: max(fit.height, minimumHeight))
        }
        if let progressBar = self.progressBar {
            let fit = progressBar.sizeThatFits(size)
            return CGSize(width: max(fit.width, minimumWidth), height: max(fit.height, minimumHeight))
        }
        if let activityIndicator = self.indeterminateProgressBar {
            let fit = activityIndicator.sizeThatFits(size)
            return CGSize(width: max(fit.width, minimumWidth), height: max(fit.height, minimumHeight))
        }
        if let checkBoxButton = self.checkBoxButton {
            let fit = checkBoxButton.sizeThatFits(size)
            return CGSize(width: max(fit.width, minimumWidth), height: max(fit.height, minimumHeight))
        }
        if let seekBar = self.seekBar {
            // A `SeekBar` has no width of its own: it takes what it is given, or Android's 48dp minimum.
            let fit = seekBar.sizeThatFits(size)
            let width = size.width.isFinite && size.width > 0 ? size.width : 48
            return CGSize(width: max(width, minimumWidth), height: max(fit.height, minimumHeight))
        }
        if let numberPicker = self.numberPicker {
            let fit = numberPicker.sizeThatFits(size)
            return CGSize(width: max(fit.width, minimumWidth), height: max(fit.height, minimumHeight))
        }

        let children = self.bridgeChildren.filter { $0.visibility != 8 }
        guard !children.isEmpty else { return CGSize(width: minimumWidth, height: minimumHeight) }
        let fittingWidth = size.width.isFinite && size.width > 0 ? size.width : 0
        let fittingHeight = size.height.isFinite && size.height > 0 ? size.height : 0
        let plans = children.map { child -> (view: AyuBridgeView, left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat, width: CGFloat, height: CGFloat) in
            let margins = child.bridgeMargins
            let fit = child.sizeThatFits(CGSize(width: max(0, fittingWidth - margins.left - margins.right), height: max(0, fittingHeight - margins.top - margins.bottom)))
            let width = child.bridgeDimension("width", available: max(0, fittingWidth - margins.left - margins.right), intrinsic: fit.width)
            let height = child.bridgeDimension("height", available: max(0, fittingHeight - margins.top - margins.bottom), intrinsic: fit.height)
            return (child, margins.left, margins.top, margins.right, margins.bottom, width, height)
        }

        if self.className == "android.widget.LinearLayout" {
            let vertical = self.orientation == 1
            let main = plans.reduce(CGFloat.zero) { total, plan in
                total + (vertical ? plan.top + plan.height + plan.bottom : plan.left + plan.width + plan.right)
            }
            let cross = plans.reduce(CGFloat.zero) { total, plan in
                max(total, vertical ? plan.left + plan.width + plan.right : plan.top + plan.height + plan.bottom)
            }
            return vertical ? CGSize(width: max(cross, minimumWidth), height: max(main, minimumHeight)) : CGSize(width: max(main, minimumWidth), height: max(cross, minimumHeight))
        }

        if self.className == AyuBridgeGridLayout.className {
            let grid = self.gridPlacement(plans.map { ($0.view, CGSize(width: $0.width, height: $0.height)) })?.size ?? .zero
            return CGSize(width: max(grid.width, minimumWidth), height: max(grid.height, minimumHeight))
        }

        if self.className == "android.widget.ScrollView" || self.className == "android.widget.HorizontalScrollView" {
            let plan = plans[0]
            return CGSize(width: max(plan.left + plan.width + plan.right, minimumWidth), height: max(plan.top + plan.height + plan.bottom, minimumHeight))
        }

        let result = plans.reduce(CGSize.zero) { result, plan in
            CGSize(width: max(result.width, plan.left + plan.width + plan.right), height: max(result.height, plan.top + plan.height + plan.bottom))
        }
        return CGSize(width: max(result.width, minimumWidth), height: max(result.height, minimumHeight))
    }

    /// Cells of a `GridLayout`; nil where Android refuses the children's specs (it throws while measuring).
    private func gridPlacement(_ children: [(view: AyuBridgeView, size: CGSize)]) -> AyuBridgeGridLayout.Placement? {
        AyuBridgeGridLayout.place(children.map { child in
            let margins = child.view.bridgeMargins
            return AyuBridgeGridLayout.Child(row: AyuBridgeGridLayout.defined(child.view.parameters["row"]),
                column: AyuBridgeGridLayout.defined(child.view.parameters["column"]), size: child.size,
                left: margins.left, top: margins.top, right: margins.right, bottom: margins.bottom)
        }, rowCount: self.members.gridRowCount, columnCount: self.members.gridColumnCount, alignmentMode: self.members.gridAlignment)
    }

    private var bridgeMargins: (left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat) {
        if let margins = self.parameters["margins"]?.array {
            let values = margins.compactMap(\.number)
            return (CGFloat(values.indices.contains(0) ? values[0] : 0), CGFloat(values.indices.contains(1) ? values[1] : 0),
                    CGFloat(values.indices.contains(2) ? values[2] : 0), CGFloat(values.indices.contains(3) ? values[3] : 0))
        }
        if let margins = self.parameters["margins"]?.object {
            return (CGFloat(margins["left"]?.number ?? 0), CGFloat(margins["top"]?.number ?? 0),
                    CGFloat(margins["right"]?.number ?? 0), CGFloat(margins["bottom"]?.number ?? 0))
        }
        return (0, 0, 0, 0)
    }

    /// A child's size while its parent is being measured. `MATCH_PARENT` is the content size here, as
    /// Android measures it against a wrapping parent; `layoutSubviews` stretches it to the final size.
    /// `ImageView.onMeasure` with `adjustViewBounds`: a dimension the LayoutParams fix (a size, or MATCH_PARENT of a
    /// known space) stays, and a wrapped one follows it by the picture's aspect ratio; with both wrapped the picture
    /// shrinks into the space. `available` is the content space, 0 or infinite where the parent sets no limit.
    private func adjustedImageSize(_ natural: CGSize, available: CGSize) -> CGSize {
        func limit(_ value: CGFloat) -> CGFloat? { value.isFinite && value > 0 ? value : nil }
        func fixed(_ key: String, _ space: CGFloat, _ padding: CGFloat) -> CGFloat? {
            let raw = self.parameters[key]?.number ?? -2
            if raw == -1 { return limit(space) }
            // A zero size with a weight is the parent's to give: the space it measures with.
            if raw == 0, (self.parameters["weight"]?.number ?? 0) > 0 { return limit(space) }
            return raw >= 0 && raw.isFinite ? max(0, CGFloat(raw) - padding) : nil
        }
        let aspect = natural.width / natural.height
        // A scroll view measures along its axis without a limit.
        var scrolls = false
        var ancestor = self.superview
        while let current = ancestor, !scrolls {
            scrolls = (current as? AyuBridgeView)?.className == "android.widget.ScrollView"
            ancestor = current.superview
        }
        let heightLimit = scrolls ? nil : limit(available.height)
        switch (fixed("width", available.width, self.padding.left + self.padding.right), fixed("height", available.height, self.padding.top + self.padding.bottom)) {
        case let (width?, height?):
            return CGSize(width: width, height: height)
        case let (width?, nil):
            return CGSize(width: width, height: min(width / aspect, heightLimit ?? .greatestFiniteMagnitude))
        case let (nil, height?):
            return CGSize(width: min(height * aspect, limit(available.width) ?? .greatestFiniteMagnitude), height: height)
        case (nil, nil):
            var width = min(natural.width, limit(available.width) ?? .greatestFiniteMagnitude)
            var height = min(natural.height, heightLimit ?? .greatestFiniteMagnitude)
            if aspect * height <= width { width = aspect * height } else if width / aspect <= height { height = width / aspect }
            return CGSize(width: width, height: height)
        }
    }

    private func bridgeDimension(_ key: String, available: CGFloat, intrinsic: CGFloat) -> CGFloat {
        let raw = self.parameters[key]?.number ?? -2
        if raw == -1 { return available > 0 ? min(available, max(0, intrinsic)) : max(0, intrinsic) }
        if raw == -2 { return max(0, intrinsic) }
        return raw.isFinite && raw >= 0 ? CGFloat(raw) : 0
    }

    /// Set on a root view by whoever sizes it from its content (the custom-view dialog).
    var onRootLayoutInvalidated: (() -> Void)?

    @MainActor func invalidateBridgeLayout() {
        self.setNeedsLayout()
        var root = self
        var current: UIView? = self.superview
        while let view = current {
            if let bridge = view as? AyuBridgeView { bridge.setNeedsLayout(); root = bridge }
            current = view.superview
        }
        root.onRootLayoutInvalidated?()
    }

    @MainActor func layoutBridgeHierarchy() {
        var owner: AyuBridgeView = self
        var current: UIView? = self.superview
        while let view = current {
            if let bridge = view as? AyuBridgeView { owner = bridge }
            current = view.superview
        }
        owner.layoutIfNeeded()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        self.updateBackgroundStyle()
        let content = self.bounds.inset(by: self.padding)
        self.label?.frame = content
        self.checkBoxButton?.frame = content
        self.textField?.frame = content
        self.textView?.frame = content
        (self.textField as? AyuBridgeBoldCursorField)?.layoutLine(in: self)
        self.image?.frame = content
        self.scrollingView?.frame = content
        self.progressBar?.frame = content
        self.indeterminateProgressBar?.frame = content
        self.numberPicker?.frame = content
        self.seekBar?.frame = content
        if let switchControl = self.switchControl {
            let thumb = switchControl.bounds.size
            switchControl.frame.origin = CGPoint(x: content.maxX - thumb.width, y: content.midY - thumb.height / 2)
            self.checkBoxButton?.frame = CGRect(x: content.minX, y: content.minY, width: max(0, content.width - thumb.width - 8), height: content.height)
        }
        self.buttonBackground?.layout(bounds: self.bounds)
        let children = self.bridgeChildren.filter { $0.visibility != 8 }
        var plans: [(view: AyuBridgeView, left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat, width: CGFloat, height: CGFloat)] = []
        for child in children {
            let margins = child.bridgeMargins
            let left = margins.left
            let top = margins.top
            let right = margins.right
            let bottom = margins.bottom
            let availableWidth = max(0, content.width - left - right)
            let availableHeight = max(0, content.height - top - bottom)
            let fit = child.sizeThatFits(CGSize(width: availableWidth, height: availableHeight))
            @MainActor func dimension(_ key: String, available: CGFloat, intrinsic: CGFloat) -> CGFloat {
                let raw = child.parameters[key]?.number ?? -2
                return raw == -1 ? available : raw == -2 ? intrinsic : CGFloat(raw)
            }
            // A scroll view measures its child unbounded along the scroll axis, whatever its LayoutParams ask.
            let width = self.className == "android.widget.HorizontalScrollView" && child.parameters["width"]?.number == -1
                ? fit.width : dimension("width", available: availableWidth, intrinsic: fit.width)
            let height = self.className == "android.widget.ScrollView" && child.parameters["height"]?.number == -1
                ? fit.height : dimension("height", available: availableHeight, intrinsic: fit.height)
            plans.append((child, left, top, right, bottom, width, height))
        }

        if self.className == "android.widget.ScrollView" {
            var cursor: CGFloat = 0
            for plan in plans {
                let availableWidth = max(0, content.width - plan.left - plan.right)
                let width = plan.view.parameters["width"]?.number == -1 ? availableWidth : plan.width
                let availableHeight = max(0, content.height - plan.top - plan.bottom)
                let height = self.scrollFillViewport ? max(plan.height, availableHeight) : plan.height
                let origin = AyuBridgeLayoutParams.scrollOrigin(gravity: AyuBridgeLayoutParams.childGravity(plan.view.parameters), vertical: true,
                    container: content.size, size: CGSize(width: width, height: height), margins: (plan.left, plan.top, plan.right, plan.bottom))
                let x = origin.x
                let y = cursor + origin.y
                plan.view.bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
                plan.view.center = CGPoint(x: x + width / 2, y: y + height / 2)
                cursor += plan.top + height + plan.bottom
            }
            self.scrollingView?.contentSize = CGSize(width: content.width, height: max(content.height, cursor))
            if let scroll = self.scrollingView {
                let maximum = max(0, scroll.contentSize.height - scroll.bounds.height)
                let offset = min(max(0, scroll.contentOffset.y), maximum)
                if scroll.contentOffset.y != offset { scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false) }
            }
        } else if self.className == "android.widget.HorizontalScrollView" {
            var cursor: CGFloat = 0
            for plan in plans {
                let availableWidth = max(0, content.width - plan.left - plan.right)
                let width = self.scrollFillViewport ? max(plan.width, availableWidth) : plan.width
                let availableHeight = max(0, content.height - plan.top - plan.bottom)
                let height = plan.view.parameters["height"]?.number == -1 ? availableHeight : plan.height
                let origin = AyuBridgeLayoutParams.scrollOrigin(gravity: AyuBridgeLayoutParams.childGravity(plan.view.parameters), vertical: false,
                    container: content.size, size: CGSize(width: width, height: height), margins: (plan.left, plan.top, plan.right, plan.bottom))
                let x = cursor + origin.x
                let y = origin.y
                plan.view.bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
                plan.view.center = CGPoint(x: x + width / 2, y: y + height / 2)
                cursor += plan.left + width + plan.right
            }
            self.scrollingView?.contentSize = CGSize(width: max(content.width, cursor), height: content.height)
            if let scroll = self.scrollingView {
                let maximum = max(0, scroll.contentSize.width - scroll.bounds.width)
                let offset = min(max(0, scroll.contentOffset.x), maximum)
                if scroll.contentOffset.x != offset { scroll.setContentOffset(CGPoint(x: offset, y: 0), animated: false) }
            }
        } else if self.className == AyuBridgeGridLayout.className {
            let placement = self.gridPlacement(plans.map { ($0.view, CGSize(width: $0.width, height: $0.height)) })
            for (index, plan) in plans.enumerated() {
                // Without a placement every child keeps a zero frame: Android shows nothing either (it throws).
                let frame = placement?.frames[index] ?? .zero
                plan.view.bounds = CGRect(origin: .zero, size: frame.size)
                plan.view.center = CGPoint(x: content.minX + frame.midX, y: content.minY + frame.midY)
            }
        } else if self.className == AyuBridgeRelativeLayout.className {
            let frames = AyuBridgeRelativeLayout.place(plans.map { .init(size: CGSize(width: $0.width, height: $0.height), margins: ($0.left, $0.top, $0.right, $0.bottom)) },
                container: content.size, gravity: self.gravity, rightToLeft: self.effectiveUserInterfaceLayoutDirection == .rightToLeft)
            for (plan, frame) in zip(plans, frames) {
                plan.view.bounds = CGRect(origin: .zero, size: frame.size)
                plan.view.center = CGPoint(x: content.minX + frame.midX, y: content.minY + frame.midY)
            }
        } else if self.className == "android.widget.LinearLayout" {
            let isVertical = self.orientation == 1
            let availableMainExtent = isVertical ? content.height : content.width
            let initialMainExtent = plans.reduce(CGFloat.zero) { total, plan in
                total + (isVertical ? plan.top + plan.height + plan.bottom : plan.left + plan.width + plan.right)
            }
            let remaining = max(0, availableMainExtent - initialMainExtent)
            let extra = AyuBridgeLinearLayoutWeights.distribute(remaining: remaining,
                weights: plans.map { $0.view.parameters["weight"]?.number ?? 0 }, weightSum: Double(self.members.weightSum))
            for index in plans.indices {
                if isVertical { plans[index].height += extra[index] }
                else { plans[index].width += extra[index] }
            }
            let totalMainExtent = plans.reduce(CGFloat.zero) { total, plan in
                total + (isVertical ? plan.top + plan.height + plan.bottom : plan.left + plan.width + plan.right)
            }
            let mainOffset = isVertical
                ? self.gravity.verticalOffset(available: content.height, extent: totalMainExtent)
                : self.gravity.horizontalOffset(available: content.width, extent: totalMainExtent, direction: self.effectiveUserInterfaceLayoutDirection)
            var cursor = mainOffset
            for plan in plans {
                let x: CGFloat
                let y: CGFloat
                if isVertical {
                    let availableWidth = max(0, content.width - plan.left - plan.right)
                    // A child's own LayoutParams gravity replaces the container's on the cross axis.
                    x = AyuBridgeLayoutParams.childGravity(plan.view.parameters).map {
                        AyuBridgeLayoutParams.horizontalOrigin(gravity: $0, container: content.width, extent: plan.width, left: plan.left, right: plan.right)
                    } ?? plan.left + self.gravity.horizontalOffset(available: availableWidth, extent: plan.width, direction: self.effectiveUserInterfaceLayoutDirection)
                    y = cursor + plan.top
                    cursor += plan.top + plan.height + plan.bottom
                } else {
                    let availableHeight = max(0, content.height - plan.top - plan.bottom)
                    x = cursor + plan.left
                    y = AyuBridgeLayoutParams.childGravity(plan.view.parameters).map {
                        AyuBridgeLayoutParams.verticalOrigin(gravity: $0, container: content.height, extent: plan.height, top: plan.top, bottom: plan.bottom, linear: true)
                    } ?? plan.top + self.gravity.verticalOffset(available: availableHeight, extent: plan.height)
                    cursor += plan.left + plan.width + plan.right
                }
                plan.view.bounds = CGRect(origin: .zero, size: CGSize(width: plan.width, height: plan.height))
                plan.view.center = CGPoint(x: content.minX + x + plan.width / 2, y: content.minY + y + plan.height / 2)
            }
        } else {
            for plan in plans {
                let originX = self.scrollingView == nil ? content.minX : 0
                let originY = self.scrollingView == nil ? content.minY : 0
                let origin = AyuBridgeLayoutParams.frameOrigin(gravity: AyuBridgeLayoutParams.childGravity(plan.view.parameters), container: content.size,
                    size: CGSize(width: plan.width, height: plan.height), margins: (plan.left, plan.top, plan.right, plan.bottom))
                let x = CGFloat(plan.view.parameters["x"]?.number ?? 0) + origin.x
                let y = CGFloat(plan.view.parameters["y"]?.number ?? 0) + origin.y
                plan.view.bounds = CGRect(origin: .zero, size: CGSize(width: plan.width, height: plan.height))
                plan.view.center = CGPoint(x: originX + x + plan.width / 2, y: originY + y + plan.height / 2)
                if self.scrollingView != nil {
                    self.scrollingView?.contentSize = CGSize(
                        width: max(content.width, plan.width + plan.left + plan.right),
                        height: max(content.height, plan.height + plan.top + plan.bottom)
                    )
                }
            }
            if plans.isEmpty { self.scrollingView?.contentSize = .zero }
        }
        // The default pivot is derived from bounds. Rebuild after the parent
        // has assigned the new layout size; explicit pivots remain untouched.
        self.updateTransformPreservingOverride()
        AyuBridgeViewMembers.didLayout(self)
    }
}

/// Plugin-authored dialog with an owned bridge view tree. The buttons deliver
/// their Python callbacks only after the native modal has been dismissed.
@MainActor final class AyuBridgeDialogViewController: UIViewController {
    private let dialogTitle: String?
    private let dialogMessage: String?
    private let content: AyuBridgeView
    private let actions: [AyuBridgeUI.DialogAction]
    private let alertActions = AyuAlertActions()
    private var scrollingMessage: UILabel?
    private let cancelable: Bool
    private var bulletin: UIView?
    private var contentScroll: UIScrollView?
    private var contentHeight: NSLayoutConstraint?
    var onDismiss: (() -> Void)?
    private var didReportDismissal = false
    /// Android's `OnShowListener`: reported once, when the dialog is on screen.
    var onShown: (() -> Void)?

    /// Android's `Dialog` with a black full-screen theme: the content view alone covers the screen.
    let isFullscreen: Bool

    fileprivate init(title: String?, message: String?, content: AyuBridgeView, actions: [AyuBridgeUI.DialogAction], cancelable: Bool, fullscreen: Bool = false) {
        self.isFullscreen = fullscreen
        self.dialogTitle = title
        self.dialogMessage = message
        self.content = content
        self.actions = actions
        self.cancelable = cancelable
        super.init(nibName: nil, bundle: nil)
        self.modalPresentationStyle = .overFullScreen
        self.modalTransitionStyle = .crossDissolve
    }
    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.accessibilityViewIsModal = true
        if self.isFullscreen {
            self.view.backgroundColor = .black
            self.content.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(self.content)
            NSLayoutConstraint.activate([
                self.content.topAnchor.constraint(equalTo: self.view.topAnchor),
                self.content.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),
                self.content.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
                self.content.trailingAnchor.constraint(equalTo: self.view.trailingAnchor)
            ])
            return
        }
        self.view.backgroundColor = UIColor.black.withAlphaComponent(0.5)

        let card = UIView()
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(card)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        if let title = self.dialogTitle, !title.isEmpty {
            let label = UILabel()
            label.text = title
            label.font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: .boldSystemFont(ofSize: 20))
            label.adjustsFontForContentSizeCategory = true
            label.accessibilityTraits.insert(.header)
            label.textAlignment = .natural
            label.numberOfLines = 0
            stack.addArrangedSubview(Self.inset(label, horizontal: Self.textInset))
        }
        // Android puts both the message and the custom view in the same scroll container.
        let scroll = UIScrollView()
        if let message = self.dialogMessage, !message.isEmpty {
            let label = UILabel()
            label.text = message
            label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16))
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .label
            label.textAlignment = .natural
            label.numberOfLines = 0
            scroll.addSubview(label)
            self.scrollingMessage = label
        }

        // Android's AlertDialog puts the custom view, MATCH_PARENT by WRAP_CONTENT, into its scroll container.
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = false
        self.content.translatesAutoresizingMaskIntoConstraints = true
        self.content.autoresizingMask = []
        scroll.addSubview(self.content)
        stack.addArrangedSubview(scroll)
        let contentHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        // Below a label's compression resistance: a tall view scrolls before the title or buttons are squeezed.
        contentHeight.priority = UILayoutPriority(740)
        contentHeight.isActive = true
        self.contentScroll = scroll
        self.contentHeight = contentHeight
        self.content.onRootLayoutInvalidated = { [weak self] in self?.viewIfLoaded?.setNeedsLayout() }

        for action in self.actions {
            let button = UIButton(type: .system)
            button.setTitle(action.title, for: .normal)
            if action.style == 1 { button.setTitleColor(.secondaryLabel, for: .normal) }
            if action.style == 2 { button.setTitleColor(.systemRed, for: .normal) }
            button.addAction(UIAction { [weak self] _ in self?.perform(action) }, for: .touchUpInside)
            self.alertActions.add(button)
        }
        if !self.actions.isEmpty { stack.addArrangedSubview(Self.inset(self.alertActions.row, horizontal: 8)) }

        // Android: min(356dp, screen - 48dp) wide; the custom view spans the whole width.
        let preferredWidth = card.widthAnchor.constraint(equalToConstant: Self.maximumWidth)
        preferredWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.centerYAnchor),
            preferredWidth,
            card.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maximumWidth),
            card.widthAnchor.constraint(lessThanOrEqualTo: self.view.safeAreaLayoutGuide.widthAnchor, constant: -Self.screenMargin),
            card.heightAnchor.constraint(lessThanOrEqualTo: self.view.safeAreaLayoutGuide.heightAnchor, constant: -Self.screenMargin),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16)
        ])
        if self.cancelable {
            let tap = UITapGestureRecognizer(target: self, action: #selector(self.backgroundTapped))
            tap.cancelsTouchesInView = false
            self.view.addGestureRecognizer(tap)
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let width = self.view.safeAreaLayoutGuide.layoutFrame.width - Self.screenMargin
        self.alertActions.fit(width: min(Self.maximumWidth, width) - 16)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        self.content.setNeedsLayout()
        guard let scroll = self.contentScroll, let contentHeight = self.contentHeight, scroll.bounds.width > 0 else { return }
        let size = Self.contentSize(of: self.content, width: scroll.bounds.width)
        var offset: CGFloat = 0
        if let message = self.scrollingMessage {
            let width = max(1, size.width - 2 * Self.textInset)
            let height = ceil(message.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
            message.frame = CGRect(x: Self.textInset, y: 0, width: width, height: height)
            offset = height + 12
        }
        let frame = CGRect(origin: CGPoint(x: 0, y: offset), size: size)
        if self.content.frame != frame { self.content.frame = frame }
        let total = CGSize(width: size.width, height: frame.maxY)
        if scroll.contentSize != total { scroll.contentSize = total }
        // A new constant lays the card out again; the measured height is then the same and the pass ends.
        if contentHeight.constant != total.height { contentHeight.constant = total.height }
    }

    static let maximumWidth: CGFloat = 356
    static let screenMargin: CGFloat = 48
    private static let textInset: CGFloat = 24

    /// The custom view as the dialog measures it: the given width, the height of its content.
    static func contentSize(of content: AyuBridgeView, width: CGFloat) -> CGSize {
        CGSize(width: width, height: ceil(content.sizeThatFits(CGSize(width: width, height: 0)).height))
    }

    private static func inset(_ view: UIView, horizontal: CGFloat) -> UIView {
        let container = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor), view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: horizontal),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -horizontal),
        ])
        return container
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let report = self.onShown
        self.onShown = nil
        // A dialog its plugin closed while it was appearing was never shown to it.
        guard !self.didReportDismissal, !self.closedUnderModal else { return }
        report?()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Covered by a presentation of its own (another dialog of the plugin over it) is not gone.
        guard self.isBeingDismissed || self.presentingViewController == nil else { return }
        self.reportDismissal()
    }

    private func reportDismissal() {
        guard !self.didReportDismissal else { return }
        self.didReportDismissal = true
        self.onDismiss?()
    }

    /// Closed by the plugin under another dialog (`AyuBridgeModal`): invisible from now on, reported as gone.
    private(set) var closedUnderModal = false
    func closeUnderModal() {
        guard !self.closedUnderModal else { return }
        self.closedUnderModal = true
        self.viewIfLoaded?.isHidden = true
        // The plugin may show the same view again.
        self.content.onRootLayoutInvalidated = nil
        if self.isViewLoaded, self.content.isDescendant(of: self.view) { self.content.removeFromSuperview() }
        self.reportDismissal()
    }

    private func perform(_ action: AyuBridgeUI.DialogAction) {
        guard !self.didReportDismissal, !self.closedUnderModal, !self.isBeingDismissed, self.presentedViewController == nil else { return }
        self.dismiss(animated: true) { action.handler() }
    }

    @objc private func backgroundTapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, self.cancelable else { return }
        let point = recognizer.location(in: self.view)
        guard !self.view.subviews.contains(where: { $0.frame.contains(point) && $0 !== self.bulletin }) else { return }
        self.cancelByUser()
    }

    /// Android's `Dialog.cancel()` from the user (a touch outside, back): the cancel listener after the dialog
    /// left, so that it can present again; the dismissal is reported as for any other way out.
    var onCancel: (() -> Void)?
    private func cancelByUser() {
        guard self.cancelable, !self.closedUnderModal, !self.isBeingDismissed else { return }
        let report = self.onCancel
        self.onCancel = nil
        self.dismiss(animated: true) { report?() }
    }

    override func accessibilityPerformEscape() -> Bool {
        guard self.cancelable, !self.isFullscreen else { return false }
        self.cancelByUser()
        return true
    }

    func showBulletin(text: String, style: String) {
        self.bulletin?.removeFromSuperview()
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textAlignment = .center
        label.backgroundColor = style == "error" ? .systemRed : style == "success" ? .systemGreen : .darkGray
        label.layer.cornerRadius = 10
        label.clipsToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.bottomAnchor, constant: -16)
        ])
        self.bulletin = label
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak label] in label?.removeFromSuperview() }
    }
}
