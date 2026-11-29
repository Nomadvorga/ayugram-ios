"""The camera tags of ``android.media.ExifInterface`` on synthetic JPEG bytes, and what it reads of other files."""
import os
import struct
import tempfile
import unittest

import test_wave7_images as images
import ayu_bridge as bridge
from _ayu_javalib import android_exif

ExifInterface = android_exif.ExifInterface


def photo(order, exposure=(1, 120), aperture=(18, 10)):
    rational = lambda numerator, denominator: struct.pack(order + "II", numerator, denominator)
    exif = [(33434, 5, 1, rational(*exposure)), (33437, 5, 1, rational(*aperture)), (34855, 3, 1, struct.pack(order + "H", 400)),
            (37386, 5, 1, rational(4250, 1000)), (42036, 2, 14, b"Wide 26mm f/2\0")]
    return images._jpeg(images._tiff(order, [(271, 2, 6, b"Maker\0")], exif))


class CameraTagTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)

    def file(self, name, data):
        path = os.path.join(self.directory.name, name)
        with open(path, "wb") as stream:
            stream.write(data)
        return path

    def test_exposure_and_aperture_are_decimal_and_the_focal_length_a_fraction(self):
        self.assertEqual((ExifInterface.TAG_EXPOSURE_TIME, ExifInterface.TAG_F_NUMBER, ExifInterface.TAG_ISO_SPEED_RATINGS,
                          ExifInterface.TAG_FOCAL_LENGTH, ExifInterface.TAG_LENS_MODEL),
                         ("ExposureTime", "FNumber", "ISOSpeedRatings", "FocalLength", "LensModel"))
        for order in "<>":
            exif = ExifInterface(self.file("a.jpg", photo(order)))
            # AOSP answers these two as ``Double.toString`` and every other rational as it is stored.
            self.assertEqual(exif.getAttribute("ExposureTime"), "0.008333333333333333")
            self.assertEqual(exif.getAttribute("FNumber"), "1.8")
            self.assertEqual(exif.getAttribute("FocalLength"), "4250/1000")
            self.assertEqual(exif.getAttribute("ISOSpeedRatings"), "400")
            self.assertEqual(exif.getAttributeInt("ISOSpeedRatings", 0), 400)
            self.assertEqual(exif.getAttribute("LensModel"), "Wide 26mm f/2")
            # The name androidx gave the sensitivity is not a tag of the platform class.
            with self.assertRaises(bridge.UnsupportedAPI):
                exif.getAttribute("PhotographicSensitivity")
        whole = ExifInterface(self.file("b.jpg", photo("<", exposure=(2, 1), aperture=(0, 0))))
        self.assertEqual((whole.getAttribute("ExposureTime"), whole.getAttribute("FNumber")), ("2.0", "NaN"))
        endless = ExifInterface(self.file("c.jpg", photo(">", exposure=(1, 0))))
        self.assertEqual(endless.getAttribute("ExposureTime"), "Infinity")
        bare = ExifInterface(self.file("d.jpg", images._sample()))
        self.assertEqual([bare.getAttribute(tag) for tag in ("ExposureTime", "FNumber", "FocalLength", "ISOSpeedRatings", "LensModel")], [None] * 5)

    def test_a_file_that_is_no_image_is_not_read_whole(self):
        video = self.file("clip.mp4", b"\x00\x00\x00\x18ftypisom" + bytes(16) + bytes(1 << 20))
        exif = ExifInterface(video)
        self.assertEqual(len(exif._data), 12)
        self.assertEqual([exif.getAttribute(tag) for tag in ("Make", "Model", "DateTime", "Orientation", "GPSLatitude", "FNumber")], [None] * 6)
        # An image is: its Exif may sit anywhere in it.
        image = self.file("a.jpg", photo("<") + bytes(4096))
        self.assertEqual(len(ExifInterface(image)._data), os.path.getsize(image))
        # A HEIF or PNG file without a readable Exif block has no attributes, as on Android.
        for name, data in (("a.heic", b"\x00\x00\x00\x18ftypheic" + bytes(64)), ("a.png", b"\x89PNG\r\n\x1a\n" + bytes(64) + b"eXIf" + bytes(8))):
            self.assertIsNone(ExifInterface(self.file(name, data)).getAttribute("Make"))
        with self.assertRaises(bridge.UnsupportedAPI):
            ExifInterface(self.file("a.raf", b"FUJIFILMCCD-RAW " + bytes(64)))


if __name__ == "__main__":
    unittest.main()
