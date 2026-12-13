"""Text selection on synthetic TL data, without an Android UI."""
import test_telegram_host as telegram
from _ayu_javalib.extera_chat_utils import ChatUtils
from _ayu_javalib.telegram_messenger import MessageObject, TLRPC as R


class ChatUtilsTests(telegram.TelegramCase):
    def select(self, text, media=None):
        message = R.TL_message()
        message.message, message.media = text, media
        return ChatUtils.getInstance().getMessageText(MessageObject(0, message), None)

    def test_text_caption_and_emoji(self):
        self.assertEqual(self.select("  🦊 fox\n"), "  🦊 fox\n")
        self.assertEqual(self.select("123"), "123")
        self.assertIsNone(self.select("👩‍💻1️⃣"))
        self.assertEqual(self.select("caption", R.TL_messageMediaPhoto()), "caption")
        self.assertIsNone(self.select("", R.TL_messageMediaPhoto()))

    def test_poll(self):
        media = R.TL_messageMediaPoll()
        media.poll = R.TL_poll()
        media.poll.question = R.TL_textWithEntities()
        media.poll.question.text = "Where?"
        for label in ("Here", "There"):
            answer = R.TL_pollAnswer()
            answer.text = R.TL_textWithEntities()
            answer.text.text = label
            media.poll.answers.add(answer)
        self.assertEqual(self.select("", media), "Where?\n\n🔘 Here\n🔘 There")

    def test_restricted_and_service(self):
        message = R.TL_message()
        message.message = "private"
        message.restriction_reason.add(R.RestrictionReason())
        for owner in (message, R.TL_messageService()):
            self.assertIsNone(ChatUtils.getInstance().getMessageText(MessageObject(0, owner), None))
