#!/usr/bin/env python3
"""Upload the signed Android release APK to Aliyun OSS and publish the catalog.

The Open WebUI download page and the Android in-app updater read the same
objects under ``pengbao/android/`` (the contract tested by
``backend/tests/unit/test_mobile_android_downloads.py`` in open-webui):

    pengbao/android/catalog.json
    pengbao/android/pengbao-ai-android-<version>.apk

The APK is uploaded and read back (size + SHA-256) before catalog.json is
switched, so a dropped or corrupted upload never points users at bad bytes.
Credentials reuse the desktop mirror's S3/OSS environment:

    S3_ENDPOINT_URL, S3_REGION_NAME, S3_BUCKET_NAME,
    S3_ACCESS_KEY_ID, S3_SECRET_ACCESS_KEY, optional S3_ADDRESSING_STYLE

boto3 must be <1.36: Aliyun OSS rejects the flexible-checksum aws-chunked
trailer newer botocore emits for uploaded objects.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

PREFIX = "pengbao/android"
FILENAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*\.apk$")
VERSION_RE = re.compile(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$")
MAX_VERSION_CODE = 2_100_000_000
APK_CONTENT_TYPE = "application/vnd.android.package-archive"
REQUIRED_ENV = (
    "S3_ENDPOINT_URL",
    "S3_REGION_NAME",
    "S3_BUCKET_NAME",
    "S3_ACCESS_KEY_ID",
    "S3_SECRET_ACCESS_KEY",
)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def versioned_name(version: str) -> str:
    if not VERSION_RE.fullmatch(version) or ".." in version:
        raise ValueError(f"version must be a safe non-v semver: {version!r}")
    name = f"pengbao-ai-android-{version}.apk"
    if not FILENAME_RE.fullmatch(name):
        raise ValueError(f"unsafe artifact filename: {name!r}")
    return name


def validate_version_code(value: int) -> int:
    if not 2 <= value <= MAX_VERSION_CODE:
        raise ValueError(f"versionCode must be 2..{MAX_VERSION_CODE}: {value}")
    return value


def catalog_document(
    *,
    version: str,
    version_code: int,
    filename: str,
    size: int,
    digest: str,
    released_at: str,
    note: str = "",
    platform_id: str = "android-arm64",
) -> dict:
    return {
        "version": version,
        "versionCode": version_code,
        "releasedAt": released_at,
        "note": note or None,
        "platforms": [
            {
                "id": platform_id,
                "filename": filename,
                "size": size,
                "sha256": digest,
                "versionCode": version_code,
            }
        ],
    }


def upload_verified(
    client,
    bucket: str,
    source: Path,
    digest: str,
    key: str,
    content_type: str,
    cache_control: str,
) -> None:
    size = source.stat().st_size
    last_error: Exception | None = None
    for attempt in range(1, 4):
        try:
            client.upload_file(
                str(source),
                bucket,
                key,
                ExtraArgs={
                    "ContentType": content_type,
                    "Metadata": {"sha256": digest},
                    "CacheControl": cache_control,
                },
            )
            obj = client.get_object(Bucket=bucket, Key=key)
            uploaded_digest = hashlib.sha256()
            uploaded_size = 0
            with obj["Body"] as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    uploaded_digest.update(chunk)
                    uploaded_size += len(chunk)
            if uploaded_size != size or uploaded_digest.hexdigest() != digest:
                raise RuntimeError(f"OSS verification failed for {key}; catalog unchanged")
            return
        except Exception as error:  # network / OSS transient errors; retry the whole upload
            last_error = error
            if attempt == 3:
                raise
            print(f"upload/verify attempt {attempt} failed for {key}: {error}; retrying", flush=True)
            time.sleep(5 * attempt)
    if last_error is not None:
        raise last_error


def put_verified(client, bucket: str, key: str, body: bytes, content_type: str) -> None:
    client.put_object(
        Bucket=bucket,
        Key=key,
        Body=body,
        ContentType=content_type,
        CacheControl="no-store",
    )
    obj = client.get_object(Bucket=bucket, Key=key)
    with obj["Body"] as stream:
        if stream.read() != body:
            raise RuntimeError(f"OSS verification failed for {key}; catalog unchanged")


def publish(
    client,
    bucket: str,
    directory: Path,
    *,
    version: str,
    version_code: int,
    sha256_value: str,
    released_at: str,
    note: str = "",
    source_sha: str = "",
    platform_id: str = "android-arm64",
    cache_control: str = "public, max-age=31536000, immutable",
) -> dict:
    filename = versioned_name(version)
    apk = directory / filename
    if not apk.is_file():
        raise FileNotFoundError(f"missing APK: {apk}")
    digest = sha256(apk)
    if digest != sha256_value:
        raise RuntimeError(f"{filename} SHA-256 is {digest}, expected {sha256_value}")
    size = apk.stat().st_size
    if size <= 0:
        raise RuntimeError(f"{filename} is empty")
    apk_key = f"{PREFIX}/{filename}"
    upload_verified(client, bucket, apk, digest, apk_key, APK_CONTENT_TYPE, cache_control)
    print(f"uploaded and SHA-256 verified {apk_key} ({size} bytes)", flush=True)

    catalog = catalog_document(
        version=version,
        version_code=version_code,
        filename=filename,
        size=size,
        digest=digest,
        released_at=released_at,
        note=note,
        platform_id=platform_id,
    )
    if source_sha:
        catalog["sourceSha"] = source_sha
    body = (json.dumps(catalog, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    catalog_key = f"{PREFIX}/catalog.json"
    put_verified(client, bucket, catalog_key, body, "application/json")
    print(f"uploaded and verified {catalog_key}", flush=True)
    return catalog


def s3_client():
    import boto3
    from botocore.config import Config

    return boto3.client(
        "s3",
        region_name=os.environ["S3_REGION_NAME"],
        endpoint_url=os.environ["S3_ENDPOINT_URL"],
        aws_access_key_id=os.environ["S3_ACCESS_KEY_ID"],
        aws_secret_access_key=os.environ["S3_SECRET_ACCESS_KEY"],
        config=Config(
            s3={"addressing_style": os.environ.get("S3_ADDRESSING_STYLE", "virtual")},
            connect_timeout=60,
            read_timeout=300,
            retries={"max_attempts": 5, "mode": "standard"},
        ),
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", required=True, help="release-assets directory holding the named APK")
    parser.add_argument("--version", required=True, help="release version name, e.g. 2.3.3")
    parser.add_argument("--version-code", required=True, type=int, help="Android versionCode")
    parser.add_argument("--sha256", required=True, help="expected APK SHA-256 (lowercase hex)")
    parser.add_argument("--released-at", default="", help="ISO-8601 UTC release time (default: now)")
    parser.add_argument("--note", default="", help="optional release note shown on the download page")
    parser.add_argument("--source-sha", default="", help="source revision recorded in the catalog")
    parser.add_argument("--platform-id", default="android-arm64", help="platform id (default android-arm64)")
    args = parser.parse_args()

    try:
        versioned_name(args.version)
        validate_version_code(args.version_code)
    except ValueError as error:
        parser.error(str(error))
    if not re.fullmatch(r"[0-9a-f]{64}", args.sha256.lower()):
        parser.error("--sha256 must be a 64-character hex digest")
    released_at = args.released_at or datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")

    missing = [name for name in REQUIRED_ENV if not os.environ.get(name)]
    if missing:
        print(f"::error::missing OSS environment: {', '.join(missing)}", file=sys.stderr)
        return 1

    try:
        publish(
            s3_client(),
            os.environ["S3_BUCKET_NAME"],
            Path(args.directory),
            version=args.version,
            version_code=args.version_code,
            sha256_value=args.sha256.lower(),
            released_at=released_at,
            note=args.note,
            source_sha=args.source_sha,
            platform_id=args.platform_id,
        )
    except Exception as error:
        print(f"::error::{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
