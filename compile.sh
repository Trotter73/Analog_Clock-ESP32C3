#!/bin/bash
# Build (and optionally flash) the clock. Everything it needs - arduino-cli,
# the ESP32 core, the libraries and the flashing tools - is downloaded
# automatically on first run, so only curl, git and python3 are required.
#
#   ./compile.sh              build + flash
#   ./compile.sh --noWrite    build only
#   PORT=/dev/ttyUSB0 ./compile.sh   use a different serial port

# Stop at the first failure instead of ploughing on with a half-working setup
set -euo pipefail
cd "$(dirname "$0")"

PORT="${PORT:-/dev/ttyACM0}"

for tool in curl git python3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "ERROR: '$tool' is required but not installed (try: sudo apt install $tool)"; exit 1; }
done

# Parse optional flags
NO_WRITE=false
for arg in "$@"; do
  if [ "$arg" == "--noWrite" ]; then
    NO_WRITE=true
  fi
done

PATH="$PWD/bin:$PATH"
if [[ ! -x bin/arduino-cli ]]; then
  echo "Downloading and installing the arduino-cli..."
  mkdir -p bin
  case "$(uname -m)" in
    x86_64)  CLI_ARCH="64bit" ;;
    aarch64) CLI_ARCH="ARM64" ;;
    armv7l)  CLI_ARCH="ARMv7" ;;
    armv6l)  CLI_ARCH="ARMv6" ;;
    *) echo "ERROR: unsupported CPU type $(uname -m)"; exit 1 ;;
  esac
  # Download the release archive directly (the official install.sh adds an
  # extra lookup of the latest version on github.com that isn't needed)
  CLI_TMP="$(mktemp)"
  curl -fSL "https://downloads.arduino.cc/arduino-cli/arduino-cli_latest_Linux_${CLI_ARCH}.tar.gz" -o "$CLI_TMP" \
    || { rm -f "$CLI_TMP"; echo "ERROR: could not download arduino-cli"; exit 1; }
  tar -xzf "$CLI_TMP" -C bin arduino-cli
  rm -f "$CLI_TMP"
fi

# TOTAL CACHE ERASE
# This clears the global cache that was causing the symbol mismatch
echo "Erasing all Arduino caches..."
rm -rf ~/.cache/arduino/sketches
rm -rf ~/.cache/arduino/cores
rm -rf ./build_cache

# Isolated Local Storage for Tools
LOCAL_DATA="/tmp/arduino_clock_cli"
mkdir -p "$LOCAL_DATA"

# The ESP32 core's flashing tool (esptool.py) is a Python program that needs
# pyserial and a few other modules. Rather than asking you to install them
# system-wide, keep them in a private virtual environment and put it first
# on the PATH, so the core's `python3 esptool.py` calls pick it up.
VENV="$LOCAL_DATA/pyenv"
if [[ ! -x "$VENV/bin/python3" ]]; then
  echo "Setting up Python environment for esptool..."
  python3 -m venv "$VENV" || { rm -rf "$VENV"; echo "ERROR: could not create a Python virtual environment (try: sudo apt install python3-venv)"; exit 1; }
  "$VENV/bin/pip" install --quiet esptool==4.5.1 || { rm -rf "$VENV"; echo "ERROR: could not install esptool's Python dependencies"; exit 1; }
fi
export PATH="$VENV/bin:$PATH"
mkdir -p "./build_cache"

# Point arduino-cli at the isolated folder, and tell it where to find the
# ESP32 board index (a fresh config only knows about Arduino's own boards, so
# without this the "core install esp32:esp32" step cannot find the core).
export ARDUINO_DIRECTORIES_DATA="$LOCAL_DATA"
export ARDUINO_DIRECTORIES_USER="$LOCAL_DATA/user"
export ARDUINO_BOARD_MANAGER_ADDITIONAL_URLS="https://espressif.github.io/arduino-esp32/package_esp32_index.json"

# Ensure core 2.0.17 is installed locally
if [[ ! -d "$LOCAL_DATA/packages/esp32/hardware/esp32/2.0.17" ]]; then
  echo "Installing private ESP32 Core 2.0.17..."
  arduino-cli core update-index
  arduino-cli core install esp32:esp32@2.0.17
fi

# Ensure required third-party libraries are installed locally
# (kept under the same isolated /tmp tree as the core/tools, not $HOME,
# since $HOME may not be stable/persistent across build environments)
ARDUINO_LIBS="$LOCAL_DATA/libraries"
mkdir -p "$ARDUINO_LIBS"

declare -A REQUIRED_LIBS=(
  ["Adafruit_GFX_Library"]="https://github.com/adafruit/Adafruit-GFX-Library.git"
  ["Adafruit_BusIO"]="https://github.com/adafruit/Adafruit_BusIO.git"
  ["Adafruit_GC9A01A"]="https://github.com/adafruit/Adafruit_GC9A01A.git"
  ["ArduinoJson"]="https://github.com/bblanchon/ArduinoJson.git"
)

for LIB_NAME in "${!REQUIRED_LIBS[@]}"; do
  LIB_PATH="$ARDUINO_LIBS/$LIB_NAME"
  if [[ ! -d "$LIB_PATH" ]]; then
    echo "Installing library $LIB_NAME..."
    git clone --depth 1 "${REQUIRED_LIBS[$LIB_NAME]}" "$LIB_PATH" || { rm -rf "$LIB_PATH"; echo "ERROR: could not download $LIB_NAME"; exit 1; }
  fi
done

# Locate the flashing tools that came with the ESP32 core, whatever version
MKLITTLEFS="$(find "$LOCAL_DATA/packages/esp32/tools/mklittlefs" -type f -name mklittlefs 2>/dev/null | head -n1)"
ESPTOOL="$(find "$LOCAL_DATA/packages/esp32/tools/esptool_py" -type f -name esptool.py 2>/dev/null | head -n1)"
[[ -n "$MKLITTLEFS" ]] || { echo "ERROR: mklittlefs not found - did the ESP32 core install fail?"; exit 1; }
[[ -n "$ESPTOOL" ]] || { echo "ERROR: esptool.py not found - did the ESP32 core install fail?"; exit 1; }

echo "Creating data image for in SPIFFS partition..."
"$MKLITTLEFS" \
  --page 256 \
  --size 0x1d0000 \
  --block 4096 \
  --create data data.img

if [ "$NO_WRITE" = false ]; then
  echo "Write data image to SPIFFS partition..."
  python3 "$ESPTOOL" \
    --port $PORT \
    --baud 921600 \
    write_flash 0x230000 data.img
else
  echo "Skipping SPIFFS flash (--noWrite enabled)"
fi

# arduino-cli insists that the sketch folder has exactly the same name as the
# main .ino file (case-sensitive on Linux). A git clone can end up with a
# differently-cased folder name, so build from a correctly named staging copy.
SKETCH_NAME="Analog_Clock-esp32c3"
SKETCH_DIR="$PWD/.sketch/$SKETCH_NAME"
rm -rf "$PWD/.sketch"
mkdir -p "$SKETCH_DIR"
cp ./*.ino ./*.h ./*.cpp partitions.csv "$SKETCH_DIR"/

# Compile with clean build path
echo "Compiling..."
arduino-cli compile --fqbn esp32:esp32:esp32c3 \
  -j 0 \
  --build-path "./build_cache" \
  --libraries "$ARDUINO_LIBS" \
  --build-property "build.extra_flags=-D CORE_DEBUG_LEVEL=0 -D BitOrder=uint8_t" \
  --build-property "build.partitions=partitions" \
  "$SKETCH_DIR"

if [ "$NO_WRITE" = false ]; then
  echo "Uploading firmware..."
  arduino-cli upload \
    --fqbn esp32:esp32:esp32c3 \
    --port $PORT \
    --input-dir "./build_cache"
else
  echo "Skipping firmware flash (--noWrite enabled)"
fi

