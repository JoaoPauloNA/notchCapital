#!/bin/bash
# statusLine do Claude Code para o notchCapital.
# Lê o JSON oficial do statusLine no stdin e grava, de forma atômica, SOMENTE
# rate_limits.five_hour e rate_limits.seven_day (used_percentage + resets_at
# válidos) em ~/Library/Application Support/notchCapital/claude-statusline.json.
# Entrada ausente/inválida: não toca no arquivo e não falha. Imprime a barra
# de status com o percentual RESTANTE de cada janela, sem dados pessoais.

JQ=/usr/bin/jq
DIR="$HOME/Library/Application Support/notchCapital"
OUT="$DIR/claude-statusline.json"

input=$(/bin/cat 2>/dev/null)

# Filtro: mantém só janelas com used_percentage em 0..100 e resets_at epoch > 0.
FILTER='
def win(k):
  (.rate_limits[k]? // null)
  | if type == "object"
       and (.used_percentage | type) == "number" and .used_percentage >= 0 and .used_percentage <= 100
       and (.resets_at | type) == "number" and .resets_at > 0 and .resets_at < 4102444800
    then {used_percentage, resets_at} else null end;
{five_hour: win("five_hour"), seven_day: win("seven_day")}
| with_entries(select(.value != null))
| if length > 0 then {rate_limits: .} else empty end'

clean=""
if [ -x "$JQ" ] && [ -n "$input" ]; then
  clean=$(printf '%s' "$input" | "$JQ" -c "$FILTER" 2>/dev/null)
fi

if [ -n "$clean" ]; then
  (
    umask 077
    /bin/mkdir -p "$DIR" 2>/dev/null && /bin/chmod 700 "$DIR" 2>/dev/null
    tmp=$(/usr/bin/mktemp "$DIR/.claude-statusline.XXXXXX" 2>/dev/null) || exit 0
    if printf '%s\n' "$clean" > "$tmp" 2>/dev/null \
       && /bin/chmod 600 "$tmp" 2>/dev/null \
       && /bin/mv -f "$tmp" "$OUT" 2>/dev/null; then
      :
    else
      /bin/rm -f "$tmp" 2>/dev/null
    fi
  )
  line=$(printf '%s' "$clean" | "$JQ" -r '
    def left: (100 - .used_percentage) | round | tostring;
    [ (.rate_limits.five_hour // empty | "5h " + left + "%"),
      (.rate_limits.seven_day // empty | "7d " + left + "%") ] | join(" · ")' 2>/dev/null)
  printf 'Claude %s\n' "$line"
else
  printf 'Claude\n'
fi
exit 0
