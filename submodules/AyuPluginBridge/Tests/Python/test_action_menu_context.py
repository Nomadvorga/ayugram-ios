import test_telegram_host as sdk


class ActionMenuContextTests(sdk.TelegramCase):
    def test_profile_condition_and_long_click_use_profile_peer(self):
        scope = self.load()
        self.host.results['telegram.screen'] = {'kind': 'other', 'account': 1}
        seen = []
        with sdk.bridge.runtime.context(scope):
            scope.instance.add_menu_item(sdk.MenuItemData(
                sdk.MenuItemType.PROFILE_ACTION_MENU, 'Profile', lambda ctx: seen.append('tap'),
                priority=-9, condition='user != null && user.id == 42',
                on_long_click=lambda ctx: seen.append((ctx['account'], ctx['userId'], ctx['dialog_id']))))
        row = self.host.last('menus.add')
        self.assertEqual((row['type'], row['priority']), ('profile_action_menu', -9))
        wire = {'account': 1, 'dialog_id': 42, 'user': sdk.user().to_bridge()}
        self.assertIs(self.fire(scope, row['condition'], wire), True)
        self.assertIs(self.fire(scope, row['condition'], dict(wire, dialog_id=43, user=sdk.user(43).to_bridge())), False)
        self.fire(scope, row['on_long_click'], wire)
        sdk.bridge.unload_plugin(scope.plugin_id)
        for key in ('condition', 'on_click', 'on_long_click'):
            with self.assertRaises(sdk.bridge.DeliveryExpired):
                self.fire(scope, row[key], wire)
        self.assertEqual(seen, [(1, 42, 42)])

    def test_group_chat_preserves_signed_dialog_and_positive_chat_id(self):
        scope = self.load()
        peer = sdk.R.TL_channel()
        peer.id, peer.title, peer.photo = 2**53 + 1, 'Group', sdk.R.TL_chatPhotoEmpty()
        self.host.results['telegram.screen'] = {'kind': 'chat', 'account': 1, 'dialog_id': -peer.id}
        seen = []
        with sdk.bridge.runtime.context(scope):
            scope.instance.add_menu_item(sdk.MenuItemData(
                sdk.MenuItemType.CHAT_ACTION_MENU, 'Chat', seen.append, priority=17,
                condition=lambda ctx: ctx['chatId'] == -ctx['dialog_id']))
        row = self.host.last('menus.add')
        self.assertEqual((row['type'], row['priority']), ('chat_action_menu', 17))
        self.assertNotIn('on_long_click', row)
        wire = {'account': 1, 'dialog_id': -peer.id, 'chat': peer.to_bridge()}
        self.assertIs(self.fire(scope, row['condition'], wire), True)
        self.fire(scope, row['on_click'], wire)
        ctx, = seen
        self.assertEqual((ctx['chat'].id, ctx['chatId'], ctx['dialog_id']), (peer.id, peer.id, -peer.id))
        self.assertTrue({'user', 'userId', 'message', 'chatFull'}.isdisjoint(ctx))
