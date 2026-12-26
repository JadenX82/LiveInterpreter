#!/usr/bin/env bash
#
# 耳译AI LiveInterpreter 版本管理脚本
#
# 用法：
#   ./scripts/version.sh current                      显示当前版本号
#   ./scripts/version.sh history                      显示版本历史
#   ./scripts/version.sh bump <major|minor|patch> "说明"   提升版本号并记录历史
#   ./scripts/version.sh tag                          为当前版本打 git tag（正式发布时）
#
# 版本号规则（语义化版本 SemVer）：
#   major  重大重构 / 不兼容变更（0.x → 1.0 表示首次正式上线）
#   minor  新增功能（新增语言、新模块等）
#   patch  Bug 修复 / 体验优化
#   —— 测试阶段不 bump 版本号，用固定文件名 LiveInterpreter-test.ipa 覆盖；
#      只有确认要正式发布时才执行 bump + tag。

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_YML="$ROOT/project.yml"
HISTORY_MD="$ROOT/VERSION_HISTORY.md"
TAG_PREFIX="V"   # 与既有 V0.1.x / V0.2.x 系列保持一致

usage() {
  sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# 从 project.yml 读取当前版本号
current_version() {
  grep -oE 'AppReleaseVersion: "[0-9]+\.[0-9]+\.[0-9]+"' "$PROJECT_YML" \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+'
}

# 计算提升后的版本号
bump_version() {
  local part="$1" cur maj min pat
  cur="$(current_version)"
  IFS='.' read -r maj min pat <<< "$cur"
  case "$part" in
    major) maj=$((maj+1)); min=0; pat=0 ;;
    minor) min=$((min+1)); pat=0 ;;
    patch) pat=$((pat+1)) ;;
    *) echo "错误：未知类型 '$part'（应为 major/minor/patch）" >&2; exit 1 ;;
  esac
  printf '%d.%d.%d' "$maj" "$min" "$pat"
}

do_bump() {
  local part="$1" msg="$2" cur new date commit type_label
  cur="$(current_version)"
  new="$(bump_version "$part")"
  [ "$new" = "$cur" ] && { echo "版本未变化，已中止" >&2; exit 1; }

  # 1) 更新 project.yml 的 AppReleaseVersion
  sed -i.bak -E "s/(AppReleaseVersion: \")[0-9]+\.[0-9]+\.[0-9]+(\")/\1${new}\2/" "$PROJECT_YML"
  rm -f "$PROJECT_YML.bak"

  # 2) 追加版本历史（插入到表格表头之后，最新在顶部）
  date="$(date +%Y-%m-%d)"
  commit="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo '-')"
  case "$part" in
    major) type_label="major" ;;
    minor) type_label="minor" ;;
    patch) type_label="patch" ;;
  esac
  local row="| ${new} | ${date} | ${type_label} | ${msg} | ${commit} |"
  python3 - "$HISTORY_MD" "$row" <<'PY'
import sys
path, row = sys.argv[1], sys.argv[2]
with open(path, encoding='utf-8') as f:
    lines = f.read().splitlines()
out, inserted = [], False
for ln in lines:
    out.append(ln)
    if not inserted and ln.strip().startswith('| ---'):
        out.append(row)
        inserted = True
if not inserted:
    out.append(row)  # 兜底：没有表头分隔行就追加到末尾
with open(path, 'w', encoding='utf-8') as f:
    f.write('\n'.join(out) + '\n')
PY

  echo "版本已提升：${cur} → ${new}"
  echo "已写入：project.yml（AppReleaseVersion） 与 VERSION_HISTORY.md"
  echo "变更说明：${msg}"
  echo
  echo "后续步骤："
  echo "  1) git add project.yml VERSION_HISTORY.md && git commit -m \"release: ${new} ${msg}\""
  echo "  2) 正式发布时执行：./scripts/version.sh tag"
}

do_tag() {
  local cur tag
  cur="$(current_version)"
  tag="${TAG_PREFIX}${cur}"
  if git -C "$ROOT" rev-parse -q --verify "refs/tags/${tag}" >/dev/null 2>&1; then
    echo "tag 已存在：${tag}" >&2
    exit 1
  fi
  git -C "$ROOT" tag -a "$tag" -m "发布 ${tag}"
  echo "已打 tag：${tag}"
  echo "推送到远程：git push origin ${tag}"
}

cmd="${1:-usage}"
case "$cmd" in
  current) current_version ;;
  history) cat "$HISTORY_MD" ;;
  bump)
    part="${2:-}"
    msg="${3:-}"
    [ -z "$part" ] && { usage; exit 1; }
    [ -z "$msg" ] && { echo "错误：请提供变更说明，如 ./scripts/version.sh bump patch \"修复后台播报\"" >&2; exit 1; }
    do_bump "$part" "$msg"
    ;;
  tag) do_tag ;;
  *) usage ;;
esac
