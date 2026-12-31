# Run by run.sh with HOME and NIX_PROFILES set: urldecode and urlencode of the zsh configuration.
set -eu
fpath=("$NIX_PROFILES/share/zsh/site-functions" $fpath)
autoload -Uz urldecode
[[ $(urldecode '%2Dn') == '-n' ]]
[[ $(urldecode '100%') == '100%' ]]
pct=$(urldecode '100%')
[[ ${#pct} -eq 4 ]]
[[ $(urldecode '100%done') == '100%done' ]]
[[ $(urldecode 'hello%0A'; print -n X) == $'hello\n\nX' ]]
[[ $(urldecode 'a%2520b') == 'a%20b' ]]
[[ $(urldecode 'a\nb') == 'a\nb' ]]
[[ $(urldecode 'a\%20b') == 'a\ b' ]]
[[ $(urldecode 'r%C3%A9sum%C3%A9') == 'résumé' ]]
[[ $(urldecode 'a%0Ab%09c') == $'a\nb\tc' ]]
match=(saved) mbegin=(3) mend=(7)
urldecode '%41' >/dev/null
[[ $match[1] == saved && $mbegin[1] == 3 && $mend[1] == 7 ]]
autoload -Uz urlencode
[[ $(urlencode $'a\nb\tc') == 'a%0Ab%09c' ]]
[[ $(urlencode -n) == '-n' ]]
[[ $(urlencode -e) == '-e' ]]
[[ $(urlencode "hello" "-r") == 'hello+-r' ]]
[[ $(urlencode -- -r) == '-r' ]]
[[ $(urlencode -- --) == '--' ]]
[[ $(urlencode -P "a b") == 'a%20b' ]]
[[ $(urlencode -rP "a b=") == 'a%20b%3D' ]]
[[ $(urlencode -) == '-' ]]
[[ $(urlencode "-rate=5") == '-rate=5' ]]
[[ $(urldecode "$(urlencode $'a\tb\nc')") == $'a\tb\nc' ]]
