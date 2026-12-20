#!/usr/bin/env python3
import base64
import dataclasses
import hashlib
import hmac
import json
import pathlib
import platform
import re
import shutil
import tarfile
import tempfile
import urllib.parse
import urllib.request


RELEASES_URL = "https://api.github.com/repos/kingscodesforyou/Paxclip/releases?per_page=30"
MAX_DOWNLOAD_BYTES = 128 * 1024 * 1024
SIGNATURE_SUFFIX = ".sig"
SIGNATURE_BYTES = 384
# Same offline publisher RSA-3072 public key pinned in src/WindowsUpdateSignature.cs.
PUBLISHER_RSA_MODULUS_B64 = (
    "vBj6wQnvb2sxygX30URel/RMZSfIrqWbhXitfs00toVifdUMHsSFibHwLKlTMcojGcPm2B+Y9OJHS/zMbKuH6gAE3YUZx6fM1E8pOrUbkD5Ojgf/e7kYi0xc13Uvi9iefE9pr4IPTz8uy//8XwkgOxdU0FWAGBsx4sc8vYF6i8VrHyDTkC7CNQLwaFypni7XbGTwq5dg1K5D70lx8cf5riw4wCQt3ilUd38EZNkl6AN6Iuax8ku8EEzoUz/fb6tKc2m+On8Fm47dO76o/DCxJeGoITD/DDcZVuAouQqsbFDWr2v2XNGYfZ/KpS3KRdnAoFkefiSfQExkk46Kcwx+MkCSBDPXT5QyN0YyIYMxuVSrsa4sA59HZ1BvKzpX34FlwXW4ltOV076iF0WO5bQJKnmh65JwbDvKAOXkXffmOchReNLRm4l7BZjPABAT+d3HJscbN3qRoTtnZMJLyVqpzlysf9jAUxUSdMmgR/1A+Jp8hkTvzetrHJqAXrVhO1ud"
)
PUBLISHER_RSA_EXPONENT_B64 = "AQAB"
_SHA256_DIGEST_INFO_PREFIX = bytes.fromhex("3031300d060960864801650304020105000420")


class UpdateError(Exception):
    pass


def trusted_download_url(value):
    parsed = urllib.parse.urlparse(str(value or ""))
    hostname = (parsed.hostname or "").casefold()
    return parsed.scheme == "https" and (
        hostname in ("github.com", "api.github.com") or
        hostname.endswith(".githubusercontent.com")
    )


@dataclasses.dataclass(frozen=True)
class UpdateCandidate:
    version: str
    release_url: str
    download_url: str
    asset_name: str
    digest: str
    size: int
    signature_url: str = ""
    architecture: str = ""


def signature_message(version, digest_hex, architecture):
    """Domain-separated message signed by the offline publisher RSA key."""
    return (
        f"Paxclip Linux {normalized_architecture(architecture)} TAR.GZ\n"
        f"{normalized_version(version)}\n"
        f"{str(digest_hex or '').strip().lower()}\n"
    ).encode("ascii")


def verify_publisher_signature(
    digest_hex,
    signature,
    version,
    architecture,
    modulus_b64=PUBLISHER_RSA_MODULUS_B64,
    exponent_b64=PUBLISHER_RSA_EXPONENT_B64,
):
    """Verify an RSASSA-PKCS1-v1_5 SHA-256 publisher signature using stdlib only."""
    if not isinstance(signature, (bytes, bytearray)):
        raise UpdateError("The Linux update publisher signature is missing or malformed.")
    modulus = base64.b64decode(modulus_b64)
    exponent = int.from_bytes(base64.b64decode(exponent_b64), "big")
    key_bytes = len(modulus)
    if key_bytes < SIGNATURE_BYTES or len(signature) != key_bytes:
        raise UpdateError("The Linux update publisher signature is missing or malformed.")
    n = int.from_bytes(modulus, "big")
    s = int.from_bytes(signature, "big")
    if not (0 <= s < n):
        raise UpdateError("The Linux update publisher signature is invalid.")
    message = signature_message(version, digest_hex, architecture)
    digest_info = _SHA256_DIGEST_INFO_PREFIX + hashlib.sha256(message).digest()
    padding_length = key_bytes - len(digest_info) - 3
    if padding_length < 8:
        raise UpdateError("The Linux update publisher signature key is invalid.")
    expected_em = b"\x00\x01" + (b"\xff" * padding_length) + b"\x00" + digest_info
    actual_em = pow(s, exponent, n).to_bytes(key_bytes, "big")
    if not hmac.compare_digest(actual_em, expected_em):
        raise UpdateError("The Linux update publisher signature is invalid.")


def normalized_version(value):
    return str(value or "").strip().lstrip("vV")


def version_parts(value):
    return tuple(int(part) for part in re.findall(r"\d+", normalized_version(value)))


def normalized_architecture(value=None):
    machine = str(value or platform.machine()).strip().lower()
    return {
        "amd64": "x86_64", "x64": "x86_64",
        "arm64": "aarch64", "armv8": "aarch64",
    }.get(machine, machine)


def fetch_releases(timeout=20):
    request = urllib.request.Request(
        RELEASES_URL,
        headers={"Accept": "application/vnd.github+json", "User-Agent": "Paxclip Linux updater"},
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            payload = response.read(4 * 1024 * 1024)
    except OSError as error:
        raise UpdateError(f"GitHub could not be reached: {error}") from error
    try:
        releases = json.loads(payload.decode("utf-8"))
    except (UnicodeError, ValueError) as error:
        raise UpdateError("GitHub returned an invalid release list.") from error
    if not isinstance(releases, list):
        raise UpdateError("GitHub returned an unexpected release list.")
    return releases


def find_update(current_version, releases=None, architecture=None):
    releases = fetch_releases() if releases is None else releases
    architecture = normalized_architecture(architecture)
    current = version_parts(current_version)
    candidates = []
    for release in releases:
        if not isinstance(release, dict) or release.get("draft") or release.get("prerelease"):
            continue
        version = normalized_version(release.get("tag_name"))
        parts = version_parts(version)
        if not parts or parts <= current:
            continue
        assets = [asset for asset in (release.get("assets") or []) if isinstance(asset, dict)]
        assets_by_name = {str(asset.get("name") or "").casefold(): asset for asset in assets}
        for asset in assets:
            name = str(asset.get("name") or "")
            lower = name.casefold()
            if not lower.startswith("paxclip-linux-gui-") or not lower.endswith(f"-linux-{architecture}.tar.gz"):
                continue
            digest = str(asset.get("digest") or "").casefold()
            size = int(asset.get("size") or 0)
            download_url = str(asset.get("browser_download_url") or "")
            release_url = str(release.get("html_url") or "")
            if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
                continue
            if not 0 < size <= MAX_DOWNLOAD_BYTES:
                continue
            if not trusted_download_url(download_url):
                continue
            sig_asset = assets_by_name.get(lower + SIGNATURE_SUFFIX)
            if not sig_asset:
                continue
            sig_size = int(sig_asset.get("size") or 0)
            sig_url = str(sig_asset.get("browser_download_url") or "")
            if sig_size != SIGNATURE_BYTES or not trusted_download_url(sig_url):
                continue
            candidates.append(UpdateCandidate(
                version, release_url, download_url, name, digest, size,
                signature_url=sig_url, architecture=architecture,
            ))
    return max(candidates, key=lambda item: version_parts(item.version), default=None)


def _safe_members(archive):
    members = archive.getmembers()
    for member in members:
        path = pathlib.PurePosixPath(member.name)
        if path.is_absolute() or ".." in path.parts or member.issym() or member.islnk():
            raise UpdateError("The update archive contains an unsafe path or link.")
        if not (member.isdir() or member.isreg()) or member.mode & 0o7000:
            raise UpdateError("The update archive contains an unsupported file type or permission.")
    return members


def stage_update(
    candidate,
    opener=None,
    modulus_b64=PUBLISHER_RSA_MODULUS_B64,
    exponent_b64=PUBLISHER_RSA_EXPONENT_B64,
):
    if not candidate.signature_url or not trusted_download_url(candidate.signature_url):
        raise UpdateError("The Linux update publisher signature URL is missing or untrusted.")
    temporary = pathlib.Path(tempfile.mkdtemp(prefix="paxclip-linux-update-"))
    archive_path = temporary / candidate.asset_name
    extract_path = temporary / "extract"
    extract_path.mkdir()
    opener = opener or urllib.request.urlopen
    request = urllib.request.Request(candidate.download_url, headers={"User-Agent": "Paxclip Linux updater"})
    sig_request = urllib.request.Request(candidate.signature_url, headers={"User-Agent": "Paxclip Linux updater"})
    digest = hashlib.sha256()
    received = 0
    try:
        with opener(request, timeout=120) as response, archive_path.open("wb") as output:
            final_url = response.geturl() if hasattr(response, "geturl") else candidate.download_url
            if not trusted_download_url(final_url):
                raise UpdateError("GitHub redirected the update download to an untrusted address.")
            while True:
                block = response.read(1024 * 1024)
                if not block:
                    break
                received += len(block)
                if received > MAX_DOWNLOAD_BYTES or received > candidate.size:
                    raise UpdateError("The update download is larger than GitHub reported.")
                digest.update(block)
                output.write(block)
        if received != candidate.size:
            raise UpdateError("The update download size does not match GitHub's release data.")
        actual_digest = digest.hexdigest()
        if actual_digest != candidate.digest.split(":", 1)[1]:
            raise UpdateError("The update download failed its SHA-256 verification.")
        with opener(sig_request, timeout=60) as sig_response:
            sig_final_url = sig_response.geturl() if hasattr(sig_response, "geturl") else candidate.signature_url
            if not trusted_download_url(sig_final_url):
                raise UpdateError("GitHub redirected the update signature download to an untrusted address.")
            signature = sig_response.read(SIGNATURE_BYTES + 1)
        if len(signature) != SIGNATURE_BYTES:
            raise UpdateError("The Linux update publisher signature is missing or malformed.")
        verify_publisher_signature(
            actual_digest,
            signature,
            candidate.version,
            candidate.architecture or normalized_architecture(),
            modulus_b64=modulus_b64,
            exponent_b64=exponent_b64,
        )
        try:
            with tarfile.open(archive_path, "r:gz") as archive:
                archive.extractall(extract_path, members=_safe_members(archive))
        except (tarfile.TarError, OSError) as error:
            raise UpdateError(f"The update archive could not be extracted: {error}") from error
        roots = [path.parent for path in extract_path.rglob("VERSION") if (path.parent / "install.sh").is_file()]
        if len(roots) != 1:
            raise UpdateError("The update archive does not contain one recognizable Paxclip package.")
        package = roots[0]
        packaged_version = normalized_version((package / "VERSION").read_text(encoding="utf-8"))
        if packaged_version != normalized_version(candidate.version):
            raise UpdateError("The packaged version does not match the GitHub release.")
        required = [
            "clipman.py", "clipman-hotkeys.py", "clipman-updater.py", "update_service.py", "context_help.py",
            "install.sh", "libexec/paxclip-gui-backend", "Manual.html", "LICENSE.txt",
            "BUILD_STAMP",
        ]
        if any(not (package / name).is_file() for name in required):
            raise UpdateError("The update package is incomplete.")
        (package / "install.sh").chmod(0o755)
        return package, temporary
    except Exception:
        shutil.rmtree(temporary, ignore_errors=True)
        raise
