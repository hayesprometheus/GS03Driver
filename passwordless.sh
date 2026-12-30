#!/bin/bash
# 让 GM550 Audio Studio 开启 GS03 时不再询问密码。
#   ./passwordless.sh              安装或更新（输入一次密码）
#   ./passwordless.sh --status     查看状态，不做改动
#   ./passwordless.sh --uninstall  卸载，恢复为每次输入密码
# 只涉及两个文件：root 所有的发送程序副本，以及只允许当前账号免密码运行这一个程序的 sudo 规则。
set -euo pipefail
sudo=/usr/bin/sudo
sender="/Applications/GM550 Audio Studio.app/Contents/MacOS/gm550-sender"
dest=/Library/PrivilegedHelperTools/local.gm550.studio.sender
rule=/etc/sudoers.d/gm550-studio
# 旧版（1.8、1.9）装的同类文件，安装或卸载时一并删除。
old=(/Library/PrivilegedHelperTools/local.gm550.studio18.sender /etc/sudoers.d/gm550-studio18)
[[ $EUID -ne 0 ]] || { echo "请不要用 sudo 运行本脚本，它会在需要时询问密码。"; exit 1; }
works() { [[ "$("$sudo" -k -n "$dest" --ping 2>/dev/null)" == "euid 0" ]]; }

case "${1:-}" in
--status)
    [[ -f "$dest" ]] && echo "发送程序副本：已安装" || echo "发送程序副本：未安装"
    if [[ -f "$dest" ]]; then cmp -s "$sender" "$dest" && echo "版本：与当前应用一致" || echo "版本：需要更新"; fi
    works && echo "免密码：可用" || echo "免密码：不可用"
    exit 0 ;;
--uninstall)
    "$sudo" /bin/rm -f "$rule" "$dest" "${old[@]}"
    works && { echo "卸载后仍可免密码运行，请检查 $rule"; exit 1; }
    echo "已卸载。之后开启会重新询问密码。"
    exit 0 ;;
"") ;;
*) echo "用法：$0 [--status|--uninstall]"; exit 64 ;;
esac

[[ -x "$sender" ]] || { echo "请先运行 ./build.sh install"; exit 1; }
tmp=$(mktemp "${TMPDIR:-/tmp}/gm550-rule.XXXXXX")
trap 'rm -f "$tmp"' EXIT
printf '# GM550 Audio Studio：只允许此账号免密码运行 GS03 发送程序\n#%s ALL=(root) NOPASSWD: %s\n' "$(id -u)" "$dest" > "$tmp"
/usr/sbin/visudo -cf "$tmp" >/dev/null || { echo "sudo 规则检查未通过，没有做任何改动。"; exit 1; }
echo "将写入：$dest"
echo "将写入：$rule"
for f in "${old[@]}"; do [[ -e "$f" ]] && echo "将删除旧版：$f"; done
echo "接下来输入一次登录密码（输入时不显示字符）。"
[[ -d /Library/PrivilegedHelperTools ]] || "$sudo" /usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
"$sudo" /usr/bin/install -o root -g wheel -m 755 "$sender" "$dest"
"$sudo" /usr/bin/install -o root -g wheel -m 440 "$tmp" "$rule"
if ! "$sudo" /usr/sbin/visudo -c >/dev/null; then
    "$sudo" /bin/rm -f "$rule" "$dest"
    echo "系统 sudo 配置检查未通过，已撤销改动。"
    exit 1
fi
works || { echo "已写入文件，但免密码未生效。可运行 $0 --uninstall 撤销。"; exit 1; }
"$sudo" /bin/rm -f "${old[@]}"
echo "安装完成：之后点「开启」不再询问密码。"
