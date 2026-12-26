#!/bin/zsh
# run-rebate-ios 驱动：编译 Debug 模拟器包、装到模拟器、用假数据启动、开深链、截图、跑单条界面测试。
# 用法见同目录 SKILL.md。所有路径相对仓库根目录（脚本会自己 cd 过去）。
set -u
ROOT=${0:A:h:h:h:h}
cd "$ROOT" || exit 1

SIM=${COULI_SIM:-booted}                 # 模拟器 UDID 或名字；默认当前已启动的那台
DD=${COULI_DERIVED:-$ROOT/.build/run-skill}  # 派生目录（.build/ 已被 .gitignore 忽略）
SPM=${COULI_SPM_DIR:-}                   # 可选：已下载好的 SourcePackages 目录，离线时用
BUNDLE=com.couli.app
APP=$DD/Build/Products/Debug-iphonesimulator/Couli.app
SHOTS=$ROOT/.build/run-skill-shots
# 不连后端：本机假服务 + 已同意隐私 + 清掉强更记录 + 隐藏调试信息（与 UITests/LoginSmokeTests 的启动参数一致）
BASE_ARGS=(-CouliPrivacyPreset consented -CouliFakeLoginServer -CouliUpdateReset 1 -CouliHideDebugInfo 1)

spm_args() { [[ -n $SPM ]] && print -r -- -clonedSourcePackagesDirPath "$SPM"; }

cmd=${1:-help}; shift 2>/dev/null
case $cmd in
  build)
    mkdir -p "$DD/logs"
    xcodegen generate > "$DD/logs/xcodegen.log" 2>&1 || { tail -5 "$DD/logs/xcodegen.log"; exit 1; }
    xcodebuild -project Couli.xcodeproj -scheme Couli -configuration Debug $(spm_args) \
      -destination "generic/platform=iOS Simulator" -derivedDataPath "$DD" ARCHS=arm64 CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
      build > "$DD/logs/build.log" 2>&1
    c=$?
    grep -E "error:" "$DD/logs/build.log" | sort -u | cut -c1-300 | head -20
    tail -1 "$DD/logs/build.log"; [[ $c == 0 ]] && print -r -- "$APP"
    exit $c ;;
  boot)
    [[ $SIM == booted ]] && { print "boot 需要 COULI_SIM=<UDID 或名字>（xcrun simctl list devices available）"; exit 2; }
    xcrun simctl boot "$SIM" 2>/dev/null
    xcrun simctl bootstatus "$SIM" -b > /dev/null && print "booted $SIM" ;;
  install)
    [[ -d $APP ]] || { print "没有 $APP，先运行 build"; exit 1; }
    xcrun simctl install "$SIM" "$APP" && print "installed $BUNDLE" ;;
  launch)
    # launch [guest|login] [额外参数...]；login = 假账号已登录
    mode=guest; [[ ${1:-} == guest || ${1:-} == login ]] && { mode=$1; shift; }
    extra=("$@"); [[ $mode == login ]] && extra=(-CouliFakeTradeLoggedIn "${extra[@]}")
    xcrun simctl terminate "$SIM" $BUNDLE 2>/dev/null
    xcrun simctl launch "$SIM" $BUNDLE "${BASE_ARGS[@]}" "${extra[@]}" ;;
  open)
    # open <路由名> [查询串]，例：open Search 'q=paper&platform=jd'；完整 URL 也可以
    [[ -z ${1:-} ]] && { print "open <Route> [query] 或 open couli-debug://r/..."; exit 2; }
    url=$1; [[ $url != *://* ]] && url="couli-debug://r/$1${2:+?$2}"
    xcrun simctl openurl "$SIM" "$url" && print "opened $url" ;;
  shot)
    mkdir -p "$SHOTS"; f=${1:-$SHOTS/$(date +%H%M%S).png}
    sleep "${COULI_SHOT_DELAY:-2}"
    xcrun simctl io "$SIM" screenshot "$f" > /dev/null 2>&1 && print -r -- "$f" ;;
  uitest)
    # uitest <测试类>[/<方法>]，例：uitest LoginSmokeTests/testGuestOrdersLoginAndLogout
    [[ -z ${1:-} || $SIM == booted ]] && { print "uitest 需要 COULI_SIM=<UDID> 和测试名"; exit 2; }
    mkdir -p "$DD/logs"
    xcodebuild test -project Couli.xcodeproj -scheme Couli -configuration Debug $(spm_args) \
      -destination "platform=iOS Simulator,id=$SIM" -derivedDataPath "$DD" -parallel-testing-enabled NO \
      -only-testing:"CouliUITests/$1" > "$DD/logs/uitest.log" 2>&1
    c=$?
    grep -oE "Test Case '[^']+' (passed|failed)" "$DD/logs/uitest.log" | sort -u
    grep -E "error: -\[" "$DD/logs/uitest.log" | cut -c1-400 | head -10
    exit $c ;;
  log)
    xcrun simctl spawn "$SIM" log show --last "${1:-2m}" --style compact --predicate 'process == "Couli"' | tail -${2:-60} ;;
  stop)
    xcrun simctl terminate "$SIM" $BUNDLE 2>/dev/null; print "stopped" ;;
  *)
    print "driver.sh build | boot | install | launch [guest|login] [args] | open <Route> [query] | shot [file] | uitest <Class[/method]> | log [2m] | stop"
    ;;
esac
