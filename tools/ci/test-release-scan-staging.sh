#!/bin/bash
# FU-X-STAGING-HOSTS-ios R 组：用合成的 .app 证明 release-scan 拦得住 staging 真实主机（照鸿蒙 R1–R5、安卓 R 组）。
#   tools/ci/test-release-scan-staging.sh        全部用例通过退出 0，任一不符退出 1，环境出错退出 2
# 用例：
#   R1 只含五个 staging 主机之一（api / stream / h5 / l / s -stg.couliapp.cn），写成 https、裸主机名、UTF-16LE 任一形式 → 扫描退出 1
#   R2 只含正式主域 couliapp.cn、api.couliapp.cn、l.couliapp.cn、*.prod.couli.invalid → 扫描退出 0（不得把正式主域也拦掉）
#   R3 照 Staging 包实际含的串合成（staging 主机 + couli-debug 等调试标记）：--self-test --expect -stg.couliapp.cn 退出 0
#   R4 同一包去掉 staging 主机：--self-test --expect -stg.couliapp.cn 退出 1（证明 verify.sh 的 Staging 自检真有牙齿）
#   R5 旧占位 staging.couli.invalid 不再是期望项：只含旧占位的合成包 --self-test --expect -stg.couliapp.cn 退出 1
#   R6 剪贴板调试计数的最近判定记录（FU-IOS-CLIP-DIAG-REASON）：只含类型名 DebugClipboardEvaluation（裸名、Swift 重整名
#      两种形态各一包）→ 扫描退出 1；含它的 Debug 形态包 --self-test --expect DebugClipboardEvaluation 退出 0，去掉它退出 1
#   R7 调试授权 get-task-allow 按实际值判断：代码签名、描述文件两处各自为 true → 退出 1，都为 false → 退出 0；
#      描述文件解不开、缺这一项、值不是布尔 → 退出 2；普通文件里出现这个名字、false 的描述文件带别的检查项 → 照样退出 1
# 只用合成文件，不碰真实构建产物；verify.sh 在 lint 阶段真跑这一步（跳过算失败）。兼容 macOS 自带 bash 3.2。
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCAN="$ROOT/tools/ci/release-scan.sh"
[ -x "$SCAN" ] || { echo "找不到可执行的 $SCAN"; exit 2; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/rs-staging.XXXXXX")" || exit 2
trap 'rm -rf "$WORK"' EXIT
FAILS=0
COUNT=0

# make_app <名字>：建一个最小的未签名 .app（Info.plist + 可执行文件），返回路径
make_app() {
    local app="$WORK/$1.app"
    mkdir -p "$app" || exit 2
    cat >"$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Fake</string><key>CFBundleIdentifier</key><string>com.example.fake</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
    printf 'fake-binary\000' >"$app/Fake" || exit 2
    echo "$app"
}

# put_utf8 <app> <文本>：把文本以 C 字符串形式写进可执行文件（与 Swift 常量串在 __cstring 里的形态相同）
put_utf8() {
    printf '\000%s\000' "$2" >>"$1/Fake" || exit 2
}

# put_utf16 <app> <文本>：UTF-16LE 写进一个资源文件
put_utf16() {
    python3 -c 'import sys; open(sys.argv[1], "ab").write(sys.argv[2].encode("utf-16-le"))' "$1/strings.dat" "$2" || exit 2
}

# expect <期望退出码> <说明> <release-scan 参数…>
expect() {
    local want="$1" label="$2" status
    shift 2
    COUNT=$((COUNT + 1))
    "$SCAN" "$@" >"$WORK/last.log" 2>&1
    status=$?
    if [ "$status" -eq "$want" ]; then
        echo "ok：${label}（退出 ${status}）"
    else
        echo "不符：${label}——期望退出 ${want}，实际 ${status}"
        grep -v "检查项：" "$WORK/last.log" | tail -n 3 | sed "s/^/    /"
        FAILS=$((FAILS + 1))
    fi
}

HOSTS="api-stg.couliapp.cn stream-stg.couliapp.cn h5-stg.couliapp.cn l-stg.couliapp.cn s-stg.couliapp.cn"
n=0
for host in $HOSTS; do
    n=$((n + 1))
    app="$(make_app "r1-https-$n")"
    put_utf8 "$app" "https://$host"
    expect 1 "R1 https://$host" "$app"
    app="$(make_app "r1-bare-$n")"
    put_utf8 "$app" "$host"
    expect 1 "R1 裸主机 $host" "$app"
    app="$(make_app "r1-utf16-$n")"
    put_utf16 "$app" "https://$host"
    expect 1 "R1 UTF-16LE https://$host" "$app"
done

n=0
for host in couliapp.cn https://couliapp.cn https://api.couliapp.cn https://l.couliapp.cn https://api.prod.couli.invalid; do
    n=$((n + 1))
    app="$(make_app "r2-$n")"
    put_utf8 "$app" "$host"
    expect 0 "R2 正式主域放行 $host" "$app"
done

app="$(make_app r3)"
for text in https://api-stg.couliapp.cn https://h5-stg.couliapp.cn https://stream-stg.couliapp.cn l-stg.couliapp.cn \
    couli-debug COULI_DEBUG_PANEL; do
    put_utf8 "$app" "$text"
done
expect 0 "R3 Staging 形态 --self-test --expect -stg.couliapp.cn" --self-test --expect -stg.couliapp.cn \
    --expect couli-debug "$app"

app="$(make_app r4)"
for text in couli-debug COULI_DEBUG_PANEL; do
    put_utf8 "$app" "$text"
done
expect 1 "R4 去掉 staging 主机后 --self-test --expect -stg.couliapp.cn" --self-test --expect -stg.couliapp.cn "$app"

app="$(make_app r5)"
for text in https://api.staging.couli.invalid couli-debug; do
    put_utf8 "$app" "$text"
done
expect 1 "R5 只有旧占位时 --self-test --expect -stg.couliapp.cn" --self-test --expect -stg.couliapp.cn "$app"

n=0
for text in DebugClipboardEvaluation '$s5Couli24DebugClipboardEvaluationV'; do
    n=$((n + 1))
    app="$(make_app "r6-$n")"
    put_utf8 "$app" "$text"
    expect 1 "R6 Release 包含 $text" "$app"
done

app="$(make_app r6-self)"
for text in COULI_DEBUG_CLIPBOARD_APP07_IOS_4e1b9a DebugClipboardEvaluation; do
    put_utf8 "$app" "$text"
done
expect 0 "R6 Debug 形态 --self-test --expect DebugClipboardEvaluation" --self-test --expect DebugClipboardEvaluation "$app"

app="$(make_app r6-missing)"
put_utf8 "$app" COULI_DEBUG_CLIPBOARD_APP07_IOS_4e1b9a
expect 1 "R6 去掉类型名后 --self-test --expect DebugClipboardEvaluation" --self-test --expect DebugClipboardEvaluation "$app"

# plist_dict <内容>：包成一份 plist
plist_dict() {
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>%s</dict></plist>\n' "$1"
}

# sign_app <app> <true|false>：换上真的 Mach-O，再用本机临时签名写进 get-task-allow
sign_app() {
    cp /usr/bin/true "$1/Fake" && plist_dict "<key>get-task-allow</key><$2/>" >"$WORK/ent.plist" &&
        codesign --force --sign - --entitlements "$WORK/ent.plist" "$1" 2>"$WORK/codesign.log" || {
        cat "$WORK/codesign.log"
        exit 2
    }
}

# put_profile <目录> <Entitlements 的内容> [外层附加内容]：用一次性自签证书合成描述文件（CMS 包着 plist，与真的同一形态）
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 2 -subj /CN=fake \
    2>/dev/null || { echo "合成测试证书失败"; exit 2; }
put_profile() {
    mkdir -p "$1" && plist_dict "<key>Entitlements</key><dict>$2</dict>${3:-}" >"$WORK/profile.plist" &&
        openssl smime -sign -binary -nodetach -outform der -signer "$WORK/cert.pem" -inkey "$WORK/key.pem" \
            -in "$WORK/profile.plist" -out "$1/embedded.mobileprovision" || exit 2
}
DENY="<key>get-task-allow</key><false/>"
ALLOW="<key>get-task-allow</key><true/>"

app="$(make_app r7-sign-false)"
sign_app "$app" false
expect 0 "R7 代码签名为 false 放行" "$app"

app="$(make_app r7-sign-true)"
sign_app "$app" true
expect 1 "R7 代码签名为 true" "$app"
expect 0 "R7 代码签名为 true 时 --self-test --expect get-task-allow" --self-test --expect get-task-allow "$app"

app="$(make_app r7-store)"
put_profile "$app" "$DENY"
sign_app "$app" false
expect 0 "R7 上架形态（签名与描述文件都为 false）放行" "$app"

app="$(make_app r7-profile-true)"
put_profile "$app" "$ALLOW"
sign_app "$app" false
expect 1 "R7 只有描述文件为 true" "$app"

app="$(make_app r7-nested)"
put_profile "$app" "$DENY"
put_profile "$app/PlugIns/Fake.appex" "$ALLOW"
expect 1 "R7 扩展里的描述文件为 true" "$app"

app="$(make_app r7-other)"
put_profile "$app" "$DENY" "<key>Name</key><string>couli-debug</string>"
expect 1 "R7 描述文件为 false 但带别的检查项" "$app"

app="$(make_app r7-text)"
put_utf8 "$app" get-task-allow
expect 1 "R7 普通文件里出现 get-task-allow" "$app"

app="$(make_app r7-junk)"
printf 'junk get-task-allow' >"$app/embedded.mobileprovision"
expect 2 "R7 描述文件解不开" "$app"

app="$(make_app r7-missing)"
put_profile "$app" ""
expect 2 "R7 描述文件缺 get-task-allow" "$app"

app="$(make_app r7-string)"
put_profile "$app" "<key>get-task-allow</key><string>false</string>"
expect 2 "R7 描述文件的 get-task-allow 不是布尔值" "$app"

if [ "$FAILS" -gt 0 ]; then
    echo "release-scan staging 主机用例：${FAILS} / ${COUNT} 不符"
    exit 1
fi
echo "release-scan staging 主机用例：${COUNT} 条全部符合"
