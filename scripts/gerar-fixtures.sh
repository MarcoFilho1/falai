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

# Frases do voz-benchmark/frases.tsv (copiadas aqui), todas distintas.
# 08, 10, 12, 13, 19, 20 (brief) + 09, 11, 14, 04, 07, 18. Cada uma tem uma
# palavra-chave única em longo.txt (mesma ordem), para detectar trechos perdidos.
FRASES=(
  "quanto eu gastei no iFood em outubro"
  "guardei 250 reais na caixinha de emergência ontem, confere se entrou"
  "quais foram as minhas maiores despesas nos últimos 3 meses"
  "meu salário caiu dia 5, quanto eu posso gastar por semana até o dia 30"
  "me lembra amanhã às 9 da manhã de mandar o relatório pro Eliabe"
  "ok, pode seguir com o plano, mas me avisa a cada etapa o que você está fazendo"
  "quanto falta pra fatura do cartão fechar e qual o valor até agora"
  "se eu comprar um fone de 1200 reais em 10 vezes, ainda sobra dinheiro no fim do mês"
  "paguei 47 reais e 90 centavos no Uber hoje, coloca na categoria transporte"
  "lê o arquivo de configuração e me explica o que cada parte faz em palavras simples"
  "para o servidor que você deixou rodando e fecha o Chrome headless"
  "escreve a mensagem do commit em português e abre o pull request pra develop"
)
PALAVRAS=(ifood caixinha despesas salário relatório etapa fatura fone transporte configuração servidor mensagem)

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
for f in "${FRASES[@]}"; do
  n=$((n+1))
  falar "$f" "$TMP/f$n.wav"
  printf "file '%s'\nfile '%s'\n" "$TMP/f$n.wav" "$TMP/gap.wav" >> "$TMP/lista.txt"
done
ffmpeg -y -loglevel error -f concat -safe 0 -i "$TMP/lista.txt" "${FMT[@]}" "$DIR/longo.wav"

printf "%s\n" "${PALAVRAS[@]}" > "$DIR/longo.txt"

# Cada palavra-chave deve aparecer em exatamente uma frase.
for w in "${PALAVRAS[@]}"; do
  c=0
  for f in "${FRASES[@]}"; do
    shopt -s nocasematch; [[ "$f" == *"$w"* ]] && c=$((c+1)); shopt -u nocasematch
  done
  [ "$c" -eq 1 ] || { echo "ERRO: palavra-chave '$w' aparece em $c frases" >&2; exit 1; }
done

# longo.wav precisa passar de 35 s (janela de 30 s do Whisper).
dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$DIR/longo.wav")
awk -v d="$dur" 'BEGIN{exit !(d>35)}' || { echo "ERRO: longo.wav com ${dur}s (<= 35 s)" >&2; exit 1; }
echo "Fixtures geradas em $DIR"
