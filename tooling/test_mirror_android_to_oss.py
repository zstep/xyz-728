"""Tests for tooling/mirror-android-to-oss.py (fake OSS client; no network).

    python3 -m unittest discover -s tooling -p 'test_mirror_android_to_oss.py'
"""

import hashlib
import importlib.util
import io
import pathlib
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parent / "mirror-android-to-oss.py"
spec = importlib.util.spec_from_file_location("mirror_android_to_oss", SCRIPT)
mirror = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mirror)


class FakeS3:
    def __init__(self):
        self.objects = {}
        self.uploads = []

    def upload_file(self, source, bucket, key, ExtraArgs=None):
        data = pathlib.Path(source).read_bytes()
        self.uploads.append((bucket, key, ExtraArgs))
        self.objects[key] = data

    def put_object(self, Bucket, Key, Body, ContentType, CacheControl):
        self.objects[Key] = Body
        self.content_types = getattr(self, "content_types", {})
        self.content_types[Key] = (ContentType, CacheControl)

    def get_object(self, Bucket, Key):
        return {"Body": io.BytesIO(self.objects[Key])}


class MirrorAndroidTest(unittest.TestCase):
    def setUp(self):
        self._sleep = mirror.time.sleep
        mirror.time.sleep = lambda _: None

    def tearDown(self):
        mirror.time.sleep = self._sleep

    def test_catalog_matches_web_contract_and_uploads_apk_first(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            apk = root / "pengbao-ai-android-2.3.3.apk"
            payload = b"PK\x03\x04signed-release-apk"
            apk.write_bytes(payload)
            digest = hashlib.sha256(payload).hexdigest()
            client = FakeS3()

            catalog = mirror.publish(
                client,
                "pengbaoai",
                root,
                version="2.3.3",
                version_code=10251234,
                sha256_value=digest,
                released_at="2026-12-29T00:00:00Z",
                note="first release",
                source_sha="abc123",
            )

            self.assertEqual(
                catalog,
                {
                    "version": "2.3.3",
                    "versionCode": 10251234,
                    "releasedAt": "2026-12-29T00:00:00Z",
                    "note": "first release",
                    "platforms": [
                        {
                            "id": "android-arm64",
                            "filename": "pengbao-ai-android-2.3.3.apk",
                            "size": len(payload),
                            "sha256": digest,
                            "versionCode": 10251234,
                        }
                    ],
                    "sourceSha": "abc123",
                },
            )
            keys = list(client.objects)
            self.assertEqual(keys, ["pengbao/android/pengbao-ai-android-2.3.3.apk", "pengbao/android/catalog.json"])
            self.assertEqual(client.objects[keys[0]], payload)
            self.assertEqual(client.content_types[keys[1]], ("application/json", "no-store"))
            self.assertEqual(
                client.uploads[0][2]["ContentType"],
                "application/vnd.android.package-archive",
            )
            self.assertEqual(client.uploads[0][2]["Metadata"], {"sha256": digest})
            self.assertEqual(json_loads(client.objects[keys[1]]), catalog)

    def test_digest_mismatch_never_uploads_or_switches_catalog(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / "pengbao-ai-android-2.3.3.apk").write_bytes(b"apk")
            client = FakeS3()
            with self.assertRaisesRegex(RuntimeError, "SHA-256"):
                mirror.publish(
                    client,
                    "bucket",
                    root,
                    version="2.3.3",
                    version_code=2,
                    sha256_value="0" * 64,
                    released_at="2026-12-29T00:00:00Z",
                )
            self.assertEqual(client.objects, {})

    def test_corrupted_readback_fails_and_leaves_catalog_alone(self):
        class Corrupt(FakeS3):
            def get_object(self, Bucket, Key):
                body = self.objects[Key]
                return {"Body": io.BytesIO(bytes(reversed(body)) if Key.endswith(".apk") else body)}

        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            payload = b"PK\x03\x04apk"
            (root / "pengbao-ai-android-2.3.3.apk").write_bytes(payload)
            client = Corrupt()
            with self.assertRaisesRegex(RuntimeError, "verification failed"):
                mirror.publish(
                    client,
                    "bucket",
                    root,
                    version="2.3.3",
                    version_code=2,
                    sha256_value=hashlib.sha256(payload).hexdigest(),
                    released_at="2026-12-29T00:00:00Z",
                )
            self.assertNotIn("pengbao/android/catalog.json", client.objects)

    def test_rejects_unsafe_versions_and_version_codes(self):
        for version in ["1.0", "1.0.0/../x", "v1.0.0", "1.0.0+build"]:
            with self.subTest(version=version):
                with self.assertRaises(ValueError):
                    mirror.versioned_name(version)
        for code in [0, 1, mirror.MAX_VERSION_CODE + 1]:
            with self.subTest(code=code):
                with self.assertRaises(ValueError):
                    mirror.validate_version_code(code)


def json_loads(data):
    import json

    return json.loads(data)


if __name__ == "__main__":
    unittest.main()
