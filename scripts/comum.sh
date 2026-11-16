# Caminhos e checagens de instalar.sh e atualizar.sh (incluído com `source`, não roda sozinho).
#
# Para testar sem tocar na conta, sobrescreva:
#   FALAI_HOME          (padrão ~/Library/Falai: Falai.app, src/, falai.log, atualizar.sh)
#   FALAI_LAUNCHAGENTS  (padrão ~/Library/LaunchAgents)
#   FALAI_SUPPORT_DIR   (padrão ~/Library/Application Support/Falai: o arquivo `ocupado`)
#   FALAI_NO_LAUNCHCTL=1  não chama launchctl, open, pkill: só mostra o que faria
#   FALAI_SIMULAR_FALHA=bootstrap  (com o anterior) simula o launchd recusando o item
#
# Por que ~/Library/Falai e não o repositório do Desktop: a privacidade do macOS (TCC) não
# deixa um LaunchAgent ler ~/Desktop.

FALAI_HOME=${FALAI_HOME:-$HOME/Library/Falai}
FALAI_LAUNCHAGENTS=${FALAI_LAUNCHAGENTS:-$HOME/Library/LaunchAgents}
FALAI_SUPPORT_DIR=${FALAI_SUPPORT_DIR:-$HOME/Library/Application Support/Falai}
FALAI_LABEL=dev.marcofilho.falai
FALAI_APP="$FALAI_HOME/Falai.app"
FALAI_EXE="$FALAI_APP/Contents/MacOS/Falai"
FALAI_PLIST="$FALAI_LAUNCHAGENTS/$FALAI_LABEL.plist"
FALAI_DOMAIN="gui/$(id -u)"

# O Falaí está ditando ou atendendo um app pelo socket? O app mantém o arquivo `ocupado`
# (com o PID dele) enquanto isso. Arquivo de um app que caiu (PID morto) não conta.
# Não pergunta pelo socket: um `start` de teste ligaria o microfone.
falai_ocupado() {
  local flag="$FALAI_SUPPORT_DIR/ocupado" pid
  [[ -f $flag ]] || return 1
  pid=$(<"$flag")
  pid=${pid//[[:space:]]/}
  [[ $pid == <-> ]] && (( pid > 0 )) && kill -0 "$pid" 2>/dev/null
}

falai_recusar_se_ocupado() {
  if falai_ocupado; then
    echo "O Falaí está ditando ou atendendo um app agora. Nada foi mudado; tente de novo quando terminar." >&2
    exit 3
  fi
}

# Roda um comando que mexe na sessão do usuário (launchctl, open, pkill), ou só mostra.
falai_sessao() {
  if [[ -n ${FALAI_NO_LAUNCHCTL:-} ]]; then
    echo "  (simulado) $*"
    # Teste do caminho de erro: FALAI_SIMULAR_FALHA=bootstrap faz `launchctl bootstrap` falhar.
    [[ -n ${FALAI_SIMULAR_FALHA:-} && ${2:-} == "$FALAI_SIMULAR_FALHA" ]] && return 1
    return 0
  fi
  "$@"
}

falai_carregado() {
  [[ -z ${FALAI_NO_LAUNCHCTL:-} ]] && launchctl print "$FALAI_DOMAIN/$FALAI_LABEL" >/dev/null 2>&1
}

falai_rodando() {
  [[ -z ${FALAI_NO_LAUNCHCTL:-} ]] && pgrep -f "^$FALAI_EXE" >/dev/null 2>&1
}

# Para o Falaí instalado: tira o job do launchd (SIGTERM → o app desliga direito) e, se
# ainda houver um aberto fora do launchd (login desligado, aberto pelo Finder), encerra.
falai_parar() {
  if falai_carregado; then
    launchctl bootout "$FALAI_DOMAIN/$FALAI_LABEL" 2>/dev/null || true
  fi
  if falai_rodando; then
    pkill -TERM -f "^$FALAI_EXE" || true
  fi
  local i
  for i in {1..30}; do
    falai_rodando || return 0
    sleep 0.5
  done
  echo "  o Falaí não fechou em 15 s; forçando" >&2
  pkill -KILL -f "^$FALAI_EXE" || true
}
