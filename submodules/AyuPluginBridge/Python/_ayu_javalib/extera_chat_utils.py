"""exteraGram text selection for an individual SDK MessageObject snapshot.

There is no live cell, open voice transcript or album layout in a TL snapshot.
Restricted snapshots are excluded even when the platform restriction is unknown.
"""
import re

from . import returns
from .telegram_messenger import MessageObject, TLRPC, _Java, _unsupported


# Match complete sequences only. In particular a bare digit is not a keycap.
_EMOJI_ONLY = re.compile(
    r"(?:[0-9#*]\ufe0f?\u20e3|[\U0001f000-\U0001faff\u2600-\u27bf\u2300-\u23ff"
    r"\u2194-\u2199\u21a9\u21aa\u2b05-\u2b07\u2b1b\u2b1c\u2b50\u2b55"
    r"\u00a9\u00ae\u203c\u2049\u2122\u2139\u3030\u303d\u3297\u3299]"
    r"[\ufe0e\ufe0f\u200d\U000e0020-\U000e007f]*)+"
)


class ChatUtils(_Java):
    @staticmethod
    def getInstance():
        return _instance

    def getMessageText(self, selectedObject, selectedObjectGroup):
        if not isinstance(selectedObject, MessageObject):
            raise TypeError("ChatUtils.getMessageText requires a MessageObject")
        if selectedObjectGroup is not None:
            raise _unsupported("ChatUtils.getMessageText requires a single message without GroupedMessages")
        owner = selectedObject.messageOwner
        if not isinstance(owner, TLRPC.TL_message) or owner.restriction_reason:
            return None
        if selectedObject.isMediaEmpty():
            text = selectedObject.messageText
        else:
            if selectedObject._media_type() in (MessageObject.TYPE_STICKER, MessageObject.TYPE_ANIMATED_STICKER):
                return None
            text = selectedObject.caption
            if text is None and isinstance(owner.media, TLRPC.TL_messageMediaPoll):
                poll = owner.media.poll
                if poll is None or poll.question is None:
                    return None
                text = poll.question.text + "\n" + "".join(
                    "\n🔘 " + (answer.text.text if answer.text is not None else "") for answer in poll.answers
                )
        return None if text is None or _EMOJI_ONLY.fullmatch(text) else text


_instance = ChatUtils()
returns(ChatUtils)(ChatUtils.getInstance)
CLASSES = {"com.exteragram.messenger.utils.ChatUtils": ChatUtils}
