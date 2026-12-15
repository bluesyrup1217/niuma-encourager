# Shared channel settings for macOS builds and the publisher.
update_host=111.228.10.63
update_prefix="https://$update_host/niuma-updates"

update_display_version() {
    local plist="$1" fallback="$2" version
    local component='(0|[1-9][0-9]*)'
    version="$(/usr/libexec/PlistBuddy -c 'Print :NiumaDisplayVersion' "$plist" 2>/dev/null || printf '%s\n' "$fallback")"
    if [[ ! "$version" =~ ^$component\.$component\.$component([a-z][a-z0-9]*)?$ ]]; then
        printf '无效的显示版本 %s\n' "$version" >&2
        return 2
    fi
    printf '%s\n' "$version"
}

update_public_key() {
    case "$1" in
        preview) printf '%s\n' 'BuM4xlvvqMMoUJ7aYgiQMsUzvDu2qks2EWgiKM5uxcE=' ;;
        stable)  printf '%s\n' 'ujbMiChrqxaZFjpTMqpKFJfx9yeAHJ0ouNJlGpr+dDU=' ;;
        *) printf '未知的更新渠道 %s\n' "$1" >&2; return 2 ;;
    esac
}

update_architecture() {
    local slices
    slices="$(lipo -archs "$1")"
    case "$slices" in
        arm64) printf 'arm64\n' ;;
        'x86_64 arm64'|'arm64 x86_64') printf 'universal\n' ;;
        *) printf '不支持的架构 %s\n' "$slices" >&2; return 2 ;;
    esac
}
