#!/usr/bin/env bash
# Gera as fixtures de áudio sintético (voz Luciana, pt-BR) em Tests/Fixtures.
# Saída: WAV 16 kHz mono PCM s16. Idempotente: sempre sobrescreve.
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"

DIR="$(cd "$(dirname "$0")/.." && pwd)/Tests/Fixtures"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$DIR"
FMT=(-ac 1 -ar 16000 -c:a pcm_s16le)

# Frases 08, 10, 12, 13, 19, 20 do voz-benchmark/frases.tsv (copiadas aqui).
FRASES=(
  "quanto eu gastei no iFood em outubro"
  "guardei 250 reais na caixinha de emergência ontem, confere se entrou"
  "quais foram as minhas maiores despesas nos últimos 3 meses"
  "meu salário caiu dia 5, quanto eu posso gastar por semana até o dia 30"
  "me lembra amanhã às 9 da manhã de mandar o relatório pro Eliabe"
  "ok, pode seguir com o plano, mas me avisa a cada etapa o que você está fazendo"
)
REPETICOES=2   # a sequência é repetida para passar de 35 s

# Fala uma frase e apara o silêncio das pontas (say adiciona o seu).
falar() { # $1 texto, $2 saída
  say -v Luciana -o "$TMP/raw.aiff" "$1"
  ffmpeg -y -loglevel error -i "$TMP/raw.aiff" -af \
    "silenceremove=start_periods=1:start_threshold=-45dB,areverse,silenceremove=start_periods=1:start_threshold=-45dB,areverse" \
    "${FMT[@]}" "$2"
}

# ifood.wav (com 0,2 s de respiro nas pontas)
falar "${FRASES[0]}" "$TMP/if.wav"
ffmpeg -y -loglevel error -i "$TMP/if.wav" -af "adelay=200:all=1,apad=pad_dur=0.2" "${FMT[@]}" "$DIR/ifood.wav"

# silencio.wav e ruido.wav (4 s)
ffmpeg -y -loglevel error -f lavfi -i "anullsrc=r=16000:cl=mono" -t 4 "${FMT[@]}" "$DIR/silencio.wav"
ffmpeg -y -loglevel error -f lavfi -i "anoisesrc=a=0.02:r=16000:c=white:d=4" "${FMT[@]}" "$DIR/ruido.wav"

# longo.wav: frases separadas por 0,8 s de silêncio
ffmpeg -y -loglevel error -f lavfi -i "anullsrc=r=16000:cl=mono" -t 0.8 "${FMT[@]}" "$TMP/gap.wav"
: > "$TMP/lista.txt"
n=0
for r in $(seq "$REPETICOES"); do
  for f in "${FRASES[@]}"; do
    n=$((n+1))
    falar "$f" "$TMP/f$n.wav"
    printf "file '%s'\nfile '%s'\n" "$TMP/f$n.wav" "$TMP/gap.wav" >> "$TMP/lista.txt"
  done
done
ffmpeg -y -loglevel error -f concat -safe 0 -i "$TMP/lista.txt" "${FMT[@]}" "$DIR/longo.wav"

printf "%s\n" ifood caixinha despesas salário relatório etapa > "$DIR/longo.txt"
echo "Fixtures geradas em $DIR"
