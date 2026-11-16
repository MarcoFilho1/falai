#!/bin/zsh
# Instala o Falaí em ~/Library/Falai/Falai.app e abre (LaunchAgent "abrir no login").
# Roda o build do checkout onde está: o do Desktop na primeira vez, ~/Library/Falai/src
# quando chamado pelo atualizar.sh.
#
#   scripts/instalar.sh
#
# Sem rodar ditado no meio: se o Falaí estiver ocupado, sai sem mexer em nada.
# Reinstalar é seguro (idempotente). Se o "Abrir no login" foi desligado nos Ajustes, a
# reinstalação respeita: não recria o item de login e só abre o app.
# Testes: as variáveis de scripts/comum.sh e FALAI_SEM_BUILD=1 (usa o build/Falai.app pronto).
set -euo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
ROOT=${0:a:h:h}
source "$ROOT/scripts/comum.sh"

falai_recusar_se_ocupado
if [[ -z ${FALAI_SEM_BUILD:-} ]]; then
  "$ROOT/scripts/build-app.sh"
fi
NOVO="$ROOT/build/Falai.app"
TEMPLATE="$ROOT/scripts/dev.falai.plist.template"
[[ -d $NOVO ]] || { echo "Falta $NOVO (rode scripts/build-app.sh)" >&2; exit 1; }
falai_recusar_se_ocupado # de novo: o build leva um tempo

# Já instalado e sem item de login = o usuário desligou "Abrir no login" nos Ajustes.
COM_LOGIN=1
if [[ -d $FALAI_APP && ! -f $FALAI_PLIST ]]; then
  COM_LOGIN=0
fi

echo "Instalar 1/3: parando o Falaí instalado"
falai_parar
# Um Falaí de desenvolvimento (build/Falai.app) aberto ficaria com o socket e o atalho.
if [[ -z ${FALAI_NO_LAUNCHCTL:-} ]] && pgrep -f "/Falai.app/Contents/MacOS/Falai" >/dev/null 2>&1; then
  echo "  aviso: há outro Falaí aberto (build de desenvolvimento?); feche-o pelo menu para o instalado assumir." >&2
fi

echo "Instalar 2/3: copiando para $FALAI_APP"
mkdir -p "$FALAI_HOME"
rm -rf "$FALAI_APP.novo"
ditto "$NOVO" "$FALAI_APP.novo"
rm -rf "$FALAI_APP"
mv "$FALAI_APP.novo" "$FALAI_APP"
codesign --verify --deep --strict "$FALAI_APP"

# Atalho para atualizar, como no PoupAI: ~/Library/Falai/atualizar.sh.
cat > "$FALAI_HOME/atualizar.sh" <<SH
#!/bin/zsh
# Gerado por scripts/instalar.sh: atualiza o Falaí para a develop (clone em src/).
export FALAI_HOME=\${FALAI_HOME:-\${0:a:h}}
if [[ -f "\$FALAI_HOME/src/scripts/atualizar.sh" ]]; then
  exec /bin/zsh "\$FALAI_HOME/src/scripts/atualizar.sh" "\$@"
fi
exec /bin/zsh "$ROOT/scripts/atualizar.sh" "\$@"
SH
chmod +x "$FALAI_HOME/atualizar.sh"

xml() {
  local s=$1
  s=${s//'&'/'&amp;'}
  s=${s//'<'/'&lt;'}
  s=${s//'>'/'&gt;'}
  print -r -- "$s"
}

echo "Instalar 3/3: abrindo"
if (( COM_LOGIN )); then
  mkdir -p "$FALAI_LAUNCHAGENTS"
  plist=$(<"$TEMPLATE")
  plist=${plist//__EXECUTAVEL__/$(xml "$FALAI_EXE")}
  plist=${plist//__LOG__/$(xml "$FALAI_HOME/falai.log")}
  print -r -- "$plist" > "$FALAI_PLIST.novo"
  plutil -lint -s "$FALAI_PLIST.novo"
  mv "$FALAI_PLIST.novo" "$FALAI_PLIST"
  falai_sessao launchctl enable "$FALAI_DOMAIN/$FALAI_LABEL" || true
  carregou=0
  for tentativa in 1 2 3; do
    if falai_sessao launchctl bootstrap "$FALAI_DOMAIN" "$FALAI_PLIST" 2>/dev/null; then
      carregou=1
      break
    fi
    # Ainda carregado (o bootout falhou)? Reiniciar o job que já está lá também serve.
    if falai_carregado && falai_sessao launchctl kickstart -k "$FALAI_DOMAIN/$FALAI_LABEL"; then
      carregou=1
      break
    fi
    sleep 1
  done
  if (( carregou )); then
    echo "Falaí instalado e aberto; abre sozinho no login ($FALAI_PLIST)."
  else
    # Nunca deixa o Falaí parado: abre direto e explica.
    falai_sessao open "$FALAI_APP" || true
    echo "Falaí instalado e aberto, mas o launchd recusou o item de login." >&2
    echo "Confira em Ajustes do Sistema → Geral → Itens de Início se o Falaí não está bloqueado em segundo plano;" >&2
    echo "depois rode scripts/instalar.sh de novo. O item de login fica gravado e vale no próximo login." >&2
  fi
else
  falai_sessao open "$FALAI_APP"
  echo "Falaí instalado e aberto. \"Abrir no login\" continua desligado (liga em Ajustes)."
fi
codesign -dv "$FALAI_APP" 2>&1 | grep -E '^(Authority|Signature)=' || true
