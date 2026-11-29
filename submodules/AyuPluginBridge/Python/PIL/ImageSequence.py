"""``PIL.ImageSequence``: the frames of an image through ``seek`` and ``tell``, as Pillow walks them.

Every frame is decoded by the host when it is sought, one at a time; the iterator returns the
image itself, positioned on the next frame, so a caller that keeps frames copies them.
"""
from __future__ import annotations


class Iterator:
    """Iterates the frames of ``im``; each step seeks ``im`` to the next frame and returns it."""

    def __init__(self, im):
        if not hasattr(im, "seek"):
            raise AttributeError("im must have seek method")
        self.im = im
        self.position = getattr(self.im, "_min_frame", 0)

    def __getitem__(self, ix):
        try:
            self.im.seek(ix)
            return self.im
        except EOFError as error:
            raise IndexError("end of sequence") from error

    def __iter__(self):
        return self

    def __next__(self):
        try:
            self.im.seek(self.position)
            self.position += 1
            return self.im
        except EOFError as error:
            raise StopIteration("end of sequence") from error


def all_frames(im, func=None):
    """Copies of every frame of an image or a list of images, each passed through ``func`` when given."""
    if not isinstance(im, list):
        im = [im]
    ims = []
    for sequence in im:
        current = sequence.tell()
        ims += [frame.copy() for frame in Iterator(sequence)]
        sequence.seek(current)
    return [func(frame) for frame in ims] if func else ims
