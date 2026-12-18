from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo


ROOT = Path(__file__).resolve().parents[1]
SERVICE = ROOT / "services" / "fraud-engine"
ARTIFACT = ROOT / ".build" / "fraud-engine.zip"
MODULES = {"__init__.py", "events.py", "lambda_handler.py", "observability.py", "processor.py",
           "rules.py", "storage.py"}


def main():
    if sys.version_info[:2] != (3, 12):
        raise SystemExit("Build the Python Lambda artifact with Python 3.12")
    ARTIFACT.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ARTIFACT.parent) as directory:
        build = Path(directory)
        staging = build / "package"
        subprocess.run([sys.executable, "-m", "pip", "--disable-pip-version-check", "install", "--no-compile",
                        "--only-binary=:all:", "--require-hashes", "--target", str(staging),
                        "-r", str(SERVICE / "requirements.lock")], check=True)
        application = staging / "fraud_engine"
        application.mkdir()
        for module in MODULES:
            shutil.copyfile(SERVICE / "fraud_engine" / module, application / module)
        package = build / "fraud-engine.zip"
        with ZipFile(package, "w") as archive:
            for file in sorted(staging.rglob("*")):
                if file.is_file() and "__pycache__" not in file.parts:
                    info = ZipInfo(file.relative_to(staging).as_posix())
                    archive.writestr(info, file.read_bytes(), compress_type=ZIP_DEFLATED, compresslevel=6)
        package.replace(ARTIFACT)
    print(f"Lambda archive built at {ARTIFACT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
