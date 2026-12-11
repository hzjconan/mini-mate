#!/usr/bin/env bash
set -euo pipefail

# One-click build, install, and launch MiniMate onto a paired physical iPhone.
# Zero LLM / token cost — invoke directly from terminal, zsh alias, or shortcut.
#
# Usage:
#   ./scripts/deploy-ios.sh [--device <UDID|名称>] [--configuration Debug|Release] [--no-launch] [--dry-run]
#   ./scripts/deploy-ios.sh --list
#   ./scripts/deploy-ios.sh --set-default <UDID|名称> | --clear-default
#
# 设备解析优先级：
#   --device 参数 > MINIMATE_IOS_DEVICE 环境变量 > 默认设备文件
#   (~/.config/minimate/deploy-device) > 自动检测（多台时交互选择）

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PROJECT="${REPO_ROOT}/App/MiniMate.xcodeproj"
SCHEME="MiniMate"
CONFIGURATION="Debug"
DEVICE_QUERY="${MINIMATE_IOS_DEVICE:-}"
NO_LAUNCH=0
DRY_RUN=0
LIST_ONLY=0
SET_DEFAULT_QUERY=""
CLEAR_DEFAULT=0

DEFAULT_DEVICE_FILE="${XDG_CONFIG_HOME:-${HOME}/.config}/minimate/deploy-device"

usage() {
  cat <<'EOF'
Usage: deploy-ios.sh [options]

Options:
  --device <UDID|名称>       目标 iPhone，可按 UDID 精确匹配或按设备名子串匹配
                             （大小写不敏感，如 --device carrie 或 --device 辣椒）
                             也可用 MINIMATE_IOS_DEVICE 环境变量指定
  --configuration <cfg>      Build configuration: Debug (default) or Release
  --no-launch                Install app without launching it
  --dry-run                  Detect device and resolve build paths without building/installing
  --list                     列出当前可用的已配对 iPhone 后退出
  --set-default <UDID|名称>  将指定设备保存为默认部署设备后退出
  --clear-default            清除默认设备后退出
  -h, --help                 Show this help message

设备解析优先级：--device > MINIMATE_IOS_DEVICE > 默认设备文件 > 自动检测。
自动检测到多台设备时会交互提示选择（非交互终端则报错并列出候选）。
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device)
      [[ $# -ge 2 ]] || { echo "Error: --device requires a UDID or name" >&2; exit 2; }
      DEVICE_QUERY="$2"
      shift 2
      ;;
    --configuration)
      [[ $# -ge 2 ]] || { echo "Error: --configuration requires a value" >&2; exit 2; }
      CONFIGURATION="$2"
      shift 2
      ;;
    --no-launch)
      NO_LAUNCH=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --list)
      LIST_ONLY=1
      shift
      ;;
    --set-default)
      [[ $# -ge 2 ]] || { echo "Error: --set-default requires a UDID or name" >&2; exit 2; }
      SET_DEFAULT_QUERY="$2"
      shift 2
      ;;
    --clear-default)
      CLEAR_DEFAULT=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# 列出所有可用的已配对 iPhone，每行输出：udid<TAB>name<TAB>transport
list_devices() {
  local tmp_json
  tmp_json="$(mktemp -t minimate-devices.XXXXXX.json)"
  xcrun devicectl list devices --json-output "${tmp_json}" >/dev/null
  python3 - "${tmp_json}" <<'PY'
import json
import sys

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)

candidates = []
for dev in data.get("result", {}).get("devices", []):
    hw = dev.get("hardwareProperties", {})
    conn = dev.get("connectionProperties", {})
    props = dev.get("deviceProperties", {})
    if hw.get("platform") != "iOS" or hw.get("deviceType") != "iPhone":
        continue
    if conn.get("pairingState") != "paired":
        continue
    if conn.get("tunnelState") == "unavailable":
        continue
    udid = hw.get("udid")
    if not udid:
        continue
    rank = 0 if conn.get("transportType") == "wired" else 1
    candidates.append((rank, udid, props.get("name", "iPhone"), conn.get("transportType") or "unknown"))

candidates.sort(key=lambda item: item[0])
for _, udid, name, transport in candidates:
    print(f"{udid}\t{name}\t{transport}")
PY
  rm -f "${tmp_json}"
}

# 在设备列表中按 UDID 精确匹配或 UDID/名称子串（大小写不敏感）匹配唯一设备。
# 用法：resolve_match <query> <devices 多行文本>；命中时输出该行，未命中/多义返回非零。
resolve_match() {
  local query="$1" devices="$2"
  MM_DEVICES="${devices}" python3 - "$query" <<'PY'
import os
import sys

query = sys.argv[1]
lines = [l for l in os.environ.get("MM_DEVICES", "").splitlines() if l.strip()]
if not lines:
    sys.exit(1)

def parse(line):
    parts = line.split("\t")
    return parts[0], parts[1] if len(parts) > 1 else "", parts[2] if len(parts) > 2 else ""

entries = [parse(l) for l in lines]

# 1. UDID 精确匹配（大小写不敏感）
exact_udid = [e for e in entries if e[0].lower() == query.lower()]
if len(exact_udid) == 1:
    print("\t".join(exact_udid[0]))
    sys.exit(0)

# 2. 名称精确匹配（大小写不敏感）
exact_name = [e for e in entries if e[1].lower() == query.lower()]
if len(exact_name) == 1:
    print("\t".join(exact_name[0]))
    sys.exit(0)

# 3. UDID 或名称子串匹配（大小写不敏感）
sub = [e for e in entries if query.lower() in e[0].lower() or query.lower() in e[1].lower()]
if len(sub) == 1:
    print("\t".join(sub[0]))
    sys.exit(0)
if len(sub) > 1:
    print("AMBIGUOUS:" + "|".join(f"{e[1]}({e[0]})" for e in sub), file=sys.stderr)
    sys.exit(3)

sys.exit(1)
PY
}

echo "[1/4] 正在检测已配对的可用 iPhone..."
DEVICES="$(list_devices || true)"

if [[ -z "${DEVICES}" ]]; then
  echo "错误：未找到可用的已配对 iPhone。请确认手机已解锁并连接至 Mac。" >&2
  exit 1
fi

DEVICE_COUNT="$(printf '%s\n' "${DEVICES}" | grep -c .)"

print_devices() {
  local default_udid=""
  [[ -f "${DEFAULT_DEVICE_FILE}" ]] && default_udid="$(cat "${DEFAULT_DEVICE_FILE}")"
  local i=1 line udid name transport marker
  while IFS=$'\t' read -r udid name transport; do
    [[ -z "${udid}" ]] && continue
    marker=""
    [[ -n "${default_udid}" && "${udid}" == "${default_udid}" ]] && marker="  ← 默认"
    printf '  %d) %s (%s, %s)%s\n' "${i}" "${name}" "${udid}" "${transport}" "${marker}"
    i=$((i + 1))
  done <<< "${DEVICES}"
}

if [[ "${LIST_ONLY}" -eq 1 ]]; then
  echo "可用设备："
  print_devices
  exit 0
fi

if [[ "${CLEAR_DEFAULT}" -eq 1 ]]; then
  rm -f "${DEFAULT_DEVICE_FILE}"
  echo "已清除默认设备。"
  exit 0
fi

if [[ -n "${SET_DEFAULT_QUERY}" ]]; then
  if ! MATCHED="$(resolve_match "${SET_DEFAULT_QUERY}" "${DEVICES}" 2>/dev/null)"; then
    echo "错误：无法唯一匹配设备「${SET_DEFAULT_QUERY}」。当前可用设备：" >&2
    print_devices >&2
    exit 1
  fi
  IFS=$'\t' read -r SD_UDID SD_NAME _ <<< "${MATCHED}"
  mkdir -p "$(dirname "${DEFAULT_DEVICE_FILE}")"
  printf '%s\n' "${SD_UDID}" > "${DEFAULT_DEVICE_FILE}"
  echo "已保存默认设备：${SD_NAME} (${SD_UDID})"
  exit 0
fi

DEVICE_NAME=""
DEVICE_TRANSPORT=""
DEVICE_ID=""

if [[ -n "${DEVICE_QUERY}" ]]; then
  # 显式指定（--device 或环境变量）：必须能在当前可用设备中唯一匹配
  if ! MATCHED="$(resolve_match "${DEVICE_QUERY}" "${DEVICES}")"; then
    echo "错误：无法唯一匹配设备「${DEVICE_QUERY}」。当前可用设备：" >&2
    print_devices >&2
    exit 1
  fi
  IFS=$'\t' read -r DEVICE_ID DEVICE_NAME DEVICE_TRANSPORT <<< "${MATCHED}"
  echo "      使用指定设备：${DEVICE_NAME} (${DEVICE_ID}, ${DEVICE_TRANSPORT})"
elif [[ -f "${DEFAULT_DEVICE_FILE}" ]] && [[ -n "$(cat "${DEFAULT_DEVICE_FILE}")" ]]; then
  # 默认设备文件：要求该设备当前可用
  DEFAULT_UDID="$(cat "${DEFAULT_DEVICE_FILE}")"
  if MATCHED="$(resolve_match "${DEFAULT_UDID}" "${DEVICES}" 2>/dev/null)"; then
    IFS=$'\t' read -r DEVICE_ID DEVICE_NAME DEVICE_TRANSPORT <<< "${MATCHED}"
    echo "      使用默认设备：${DEVICE_NAME} (${DEVICE_ID}, ${DEVICE_TRANSPORT})"
  else
    echo "      ⚠️ 默认设备 (${DEFAULT_UDID}) 当前不可用，回退到自动检测。" >&2
  fi
fi

if [[ -z "${DEVICE_ID}" ]]; then
  if [[ "${DEVICE_COUNT}" -eq 1 ]]; then
    IFS=$'\t' read -r DEVICE_ID DEVICE_NAME DEVICE_TRANSPORT <<< "${DEVICES}"
    echo "      命中设备：${DEVICE_NAME} (${DEVICE_ID}, ${DEVICE_TRANSPORT})"
  elif [[ -t 0 ]]; then
    # 多台设备且为交互终端：提示选择
    echo "      检测到 ${DEVICE_COUNT} 台可用 iPhone："
    print_devices
    printf "      请选择设备 [1-%s]（回车选 1）：" "${DEVICE_COUNT}"
    read -r choice
    choice="${choice:-1}"
    if ! [[ "${choice}" =~ ^[0-9]+$ ]] || [[ "${choice}" -lt 1 || "${choice}" -gt "${DEVICE_COUNT}" ]]; then
      echo "错误：无效选择「${choice}」。" >&2
      exit 1
    fi
    SELECTED="$(printf '%s\n' "${DEVICES}" | sed -n "${choice}p")"
    IFS=$'\t' read -r DEVICE_ID DEVICE_NAME DEVICE_TRANSPORT <<< "${SELECTED}"
    echo "      已选择：${DEVICE_NAME} (${DEVICE_ID}, ${DEVICE_TRANSPORT})"
    printf "      是否将 %s 设为默认设备？[y/N]：" "${DEVICE_NAME}"
    read -r save_default
    if [[ "${save_default}" =~ ^[Yy]$ ]]; then
      mkdir -p "$(dirname "${DEFAULT_DEVICE_FILE}")"
      printf '%s\n' "${DEVICE_ID}" > "${DEFAULT_DEVICE_FILE}"
      echo "      已保存默认设备（可用 --clear-default 清除）。"
    fi
  else
    echo "错误：检测到 ${DEVICE_COUNT} 台可用 iPhone，非交互终端无法选择。请用 --device 指定：" >&2
    print_devices >&2
    exit 1
  fi
fi

echo "[2/4] 正在解析构建产物路径与 Bundle ID (${CONFIGURATION})..."
BUILD_SETTINGS="$(xcodebuild -project "${PROJECT}" -scheme "${SCHEME}" -configuration "${CONFIGURATION}" -destination "id=${DEVICE_ID}" -showBuildSettings)"
TARGET_BUILD_DIR="$(printf '%s\n' "${BUILD_SETTINGS}" | awk -F ' = ' '$1 ~ /^[[:space:]]*TARGET_BUILD_DIR$/ {print $2; exit}')"
FULL_PRODUCT_NAME="$(printf '%s\n' "${BUILD_SETTINGS}" | awk -F ' = ' '$1 ~ /^[[:space:]]*FULL_PRODUCT_NAME$/ {print $2; exit}')"
BUNDLE_ID="$(printf '%s\n' "${BUILD_SETTINGS}" | awk -F ' = ' '$1 ~ /^[[:space:]]*PRODUCT_BUNDLE_IDENTIFIER$/ {print $2; exit}')"

if [[ -z "${TARGET_BUILD_DIR}" || -z "${FULL_PRODUCT_NAME}" || -z "${BUNDLE_ID}" ]]; then
  echo "错误：无法从 xcodebuild -showBuildSettings 解析产物路径或 Bundle ID。" >&2
  exit 1
fi
APP_PATH="${TARGET_BUILD_DIR}/${FULL_PRODUCT_NAME}"
echo "      App 路径：${APP_PATH}"
echo "      Bundle ID：${BUNDLE_ID}"

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "[dry-run] 检查通过，未执行构建与安装。"
  exit 0
fi

echo "[3/4] 正在签名编译 ${SCHEME} (${CONFIGURATION})..."
xcodebuild \
  -project "${PROJECT}" \
  -scheme "${SCHEME}" \
  -configuration "${CONFIGURATION}" \
  -destination "id=${DEVICE_ID}" \
  -allowProvisioningUpdates \
  build

if [[ ! -d "${APP_PATH}" ]]; then
  echo "错误：构建完成但未找到 ${APP_PATH}" >&2
  exit 1
fi

echo "[4/4] 正在安装到设备 ${DEVICE_NAME} (${DEVICE_ID})..."
xcrun devicectl device install app --device "${DEVICE_ID}" "${APP_PATH}"

if [[ "${NO_LAUNCH}" -eq 0 ]]; then
  echo "      正在启动 ${BUNDLE_ID}..."
  xcrun devicectl device process launch --device "${DEVICE_ID}" "${BUNDLE_ID}"
fi

echo "✅ 部署完成：${DEVICE_NAME} (${BUNDLE_ID})"
