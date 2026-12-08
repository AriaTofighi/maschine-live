"""Sign a local MK3Live build with the same identity on every update."""
import fcntl
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import tempfile


NAME = "MK3Live Local Build"
IDENTIFIER = "local.maschinelive.host"


def certificate_hash(keychain):
    listing = subprocess.check_output(
        ["security", "find-certificate", "-a", "-Z", "-c", NAME, keychain], text=True
    )
    hashes = re.findall(r"^SHA-1 hash: ([0-9A-Fa-f]{40})$", listing, re.MULTILINE)
    if len(hashes) > 1:
        sys.exit(f"Multiple {NAME} certificates found. Select one with MK3_SIGN_IDENTITY.")
    return next(iter(hashes), None)


def create_identity(keychain):
    # Only the non-exportable Keychain copy survives the import.
    with tempfile.TemporaryDirectory(prefix="mk3live-sign-") as scratch:
        openssl = "/usr/bin/openssl"
        subprocess.run([
            openssl, "req", "-newkey", "rsa:3072", "-sha256", "-nodes", "-x509",
            "-days", "7300", "-subj", f"/CN={NAME}", "-keyout", "key", "-out", "cert",
            "-addext", "basicConstraints=critical,CA:FALSE",
            "-addext", "keyUsage=critical,digitalSignature",
            "-addext", "extendedKeyUsage=critical,codeSigning",
        ], cwd=scratch, check=True)
        password = secrets.token_hex(32)
        subprocess.run([
            openssl, "pkcs12", "-export", "-inkey", "key", "-in", "cert",
            "-out", "identity.p12", "-passout", "stdin",
        ], cwd=scratch, input=password + "\n", text=True, check=True)
        subprocess.run([
            "security", "import", "identity.p12", "-f", "pkcs12", "-P", password,
            "-x", "-T", "/usr/bin/codesign", "-k", keychain,
        ], cwd=scratch, check=True)


def resolve_identity():
    """The signing identity and the keychain it lives in (None when MK3_SIGN_IDENTITY names it)."""
    identity = os.environ.get("MK3_SIGN_IDENTITY")
    if identity:
        return identity, None
    keychain = Path(subprocess.check_output(
        ["security", "default-keychain", "-d", "user"], text=True
    ).strip().strip('"'))
    # Concurrent first builds must pick the same certificate.
    directory = os.open(keychain.parent, os.O_RDONLY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX)
        identity = certificate_hash(keychain)
        if not identity:
            create_identity(keychain)
            identity = certificate_hash(keychain)
            if not identity:
                sys.exit("The imported MK3Live signing certificate could not be found.")
    finally:
        os.close(directory)
    return identity, keychain


def sign_code(path, identifier, identity, keychain):
    args = ["codesign", "--force", "--identifier", identifier]
    if keychain is not None:
        requirement = f'designated => identifier "{identifier}" and certificate leaf = H"{identity}"'
        args.extend(["--keychain", str(keychain), "-r=" + requirement])
    subprocess.run([*args, "--sign", identity, str(path)], check=True)


def sign(app):
    identity, keychain = resolve_identity()
    sign_code(app, IDENTIFIER, identity, keychain)


if __name__ == "__main__":
    sign(sys.argv[1])
