import Foundation
import XCTest
@testable import AyuPluginBridge

/// The notification classes used by a synthetic plugin through the real interpreter and SDK, up to
/// the notification center: a test process has no application bundle for the system's center, so
/// nothing here reaches `notifications.post` or `notifications.enabled`.
@MainActor
final class AyuWave9NotificationsEndToEndTests: XCTestCase {
    private static let plugin = AyuEndToEnd.recorder + #"""

    from android.app import Notification
    from android.content import Context
    from base_plugin import BasePlugin
    from java import jclass
    from org.telegram.messenger import ApplicationLoader, R, UserConfig


    class Plugin(BasePlugin, Recorder):
        def on_plugin_load(self):
            ctx = ApplicationLoader.applicationContext
            nm = ctx.getSystemService(ctx.NOTIFICATION_SERVICE)
            NotificationManager = jclass("android.app.NotificationManager")
            NotificationChannel = jclass("android.app.NotificationChannel")
            NotificationCompat = jclass("androidx.core.app.NotificationCompat")
            PendingIntent = jclass("android.app.PendingIntent")
            self.record("before", lambda: nm.getNotificationChannel("c") is None)
            channel = NotificationChannel("c", "C", NotificationManager.IMPORTANCE_HIGH)
            channel.setDescription("d")
            channel.enableVibration(True)
            nm.createNotificationChannel(channel)
            self.record("after", lambda: [nm.getNotificationChannel("c").getName(), isinstance(nm, NotificationManager)])
            b = NotificationCompat.Builder(ctx, "missing")
            info = ctx.getApplicationInfo()
            self.record("info", lambda: [isinstance(info.icon, int), info.packageName == ctx.getPackageName()])
            b.setSmallIcon(info.icon)
            b.setContentTitle("Title")
            b.setContentText("text")
            b.setStyle(NotificationCompat.BigTextStyle().bigText("text"))
            b.setPriority(1)
            b.setAutoCancel(True)
            b.setDefaults(-1)
            launch = ctx.getPackageManager().getLaunchIntentForPackage(ctx.getPackageName())
            self.record("unflagged", lambda: PendingIntent.getActivity(ctx, 9001, launch, 0x08000000 | 0x20000000))
            self.record("flagged", lambda: b.setContentIntent(PendingIntent.getActivity(ctx, 9001, launch, 0x08000000 | 0x04000000)) is b)
            self.record("dropped", lambda: nm.notify(9001, b.build()))
            self.record("copy", lambda: [nm.getNotificationChannel("c") is not nm.getNotificationChannel("c"), ctx.getSystemService(Context.NOTIFICATION_SERVICE) is nm])
            platform = Notification.Builder(ctx, "c").setContentTitle("t").setContentText("b").setAutoCancel(True).setPriority(Notification.PRIORITY_HIGH)
            self.record("platform", lambda: [platform.setSmallIcon(getattr(R.drawable, "ic_launcher", 0)) is platform, platform.build().getChannelId()])
            # No small icon: Android does not show it, and so nothing reaches the center either.
            self.record("iconless", lambda: nm.notify(1, Notification.Builder(ctx, "c").setContentTitle("t").build()))
            self.record("saved", lambda: UserConfig.getInstance(0).saveConfig(True))
    """#

    func testAPluginBuildsANotificationThroughTheSystemService() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_notifications", Self.plugin))
        let stored = stack.stored(id)
        await stack.remove(id)
        XCTAssertEqual(stored["before"], .bool(true))
        XCTAssertEqual(stored["after"], .array([.string("C"), .bool(true)]))
        XCTAssertEqual(stored["info"], .array([.bool(true), .bool(true)]))
        XCTAssertEqual(stored["unflagged"]?.string?.hasPrefix("!IllegalArgumentException: java.lang.IllegalArgumentException: com.exteragram.messenger: Targeting S+"), true,
                       "\(stored["unflagged"] ?? .null)")
        XCTAssertEqual(stored["flagged"], .bool(true))
        // No channel of that id: Android drops the notification, and so nothing reaches the center.
        XCTAssertEqual(stored["dropped"], .null)
        XCTAssertEqual(stored["copy"], .array([.bool(true), .bool(true)]))
        XCTAssertEqual(stored["platform"], .array([.bool(true), .string("c")]))
        XCTAssertEqual(stored["iconless"], .null)
        XCTAssertEqual(stored["saved"], .null)
    }
}
