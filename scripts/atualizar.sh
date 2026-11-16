#!/bin/zsh
# Atualiza o Falaí instalado para a develop do GitHub: puxa o clone dedicado em
# ~/Library/Falai/src (cria na primeira vez), reinstala com o instalar.sh dele e reinicia.
#
#   ~/Library/Falai/atualizar.sh       (atalho criado pelo instalar.sh)
#   scripts/atualizar.sh               (do repositório, na primeira vez)
#
# Recusa (sai com 3, sem mexer em nada) enquanto houver um ditado ou um app usando o
# socket: o Falaí mantém o arquivo ~/Library/Application Support/Falai/ocupado nesse tempo.
# O instalar.sh confere de novo logo antes de parar o app (o build leva um tempo).
# Testes: FALAI_REPO (padrão: o origin deste repositório), FALAI_BRANCH (develop) e as
# variáveis de scripts/comum.sh.
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
HERE=${0:a:h}
source "$HERE/comum.sh"
SRC="$FALAI_HOME/src"
FALAI_BRANCH=${FALAI_BRANCH:-develop}
if [[ -z ${FALAI_REPO:-} ]]; then
  FALAI_REPO=$(git -C "$HERE/.." remote get-url origin 2>/dev/null || echo https://github.com/MarcoFilho1/falai.git)
fi

falai_recusar_se_ocupado
if [[ -d $SRC/.git ]]; then
  echo "Atualizar: git pull em $SRC"
  git -C "$SRC" pull --ff-only
else
  echo "Atualizar: primeiro clone da $FALAI_BRANCH em $SRC"
  mkdir -p "$FALAI_HOME"
  git clone --branch "$FALAI_BRANCH" "$FALAI_REPO" "$SRC"
fi
if [[ ! -f $SRC/scripts/instalar.sh ]]; then
  echo "A $FALAI_BRANCH ainda não tem scripts/instalar.sh (o PR da instalação já entrou?)." >&2
  exit 1
fi
# O instalar.sh da versão nova: para, copia, recarrega o LaunchAgent e abre (o reinício).
exec /bin/zsh "$SRC/scripts/instalar.sh"
