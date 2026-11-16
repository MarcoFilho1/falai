#!/bin/zsh
# Cria uma vez o certificado autoassinado "Falai Dev" para assinar o Falaí.
#
# Com uma assinatura estável o macOS lembra Microfone e Acessibilidade entre atualizações;
# com a assinatura ad-hoc (sem certificado) ela muda a cada build e o macOS pode pedir as
# permissões de novo depois de cada atualização.
#
#   scripts/criar-certificado.sh            # cria; pede a senha do Mac (janela + terminal)
#   scripts/criar-certificado.sh --simular  # só mostra o que faria, não mexe no chaveiro
#
# Sai sem fazer nada se a identidade já existir. Se algo falhar, nada quebra: o
# build-app.sh continua assinando ad-hoc.
set -euo pipefail
# /usr/bin primeiro: o openssl do sistema (LibreSSL) gera um .p12 que o `security` importa
# (o OpenSSL 3 do Homebrew usa uma cifra que o chaveiro não lê sem -legacy).
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
NOME="Falai Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
SIMULAR=0
case "${1:-}" in
  --simular) SIMULAR=1 ;;
  "") ;;
  *) echo "uso: $0 [--simular]" >&2; exit 2 ;;
esac

passo() {
  if (( SIMULAR )); then
    print -r -- "  (simulado) ${(q-)@}"
  else
    "$@"
  fi
}

if security find-identity -v -p codesigning | grep -q "\"$NOME\""; then
  echo "A identidade \"$NOME\" já existe no chaveiro; nada a fazer."
  exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

if security find-certificate -c "$NOME" "$KEYCHAIN" >/dev/null 2>&1; then
  # Uma rodada anterior importou e parou antes da confiança: reaproveita o que está lá.
  echo "1/3 certificado \"$NOME\" já está no chaveiro (falta confiar nele)"
  security find-certificate -c "$NOME" -p "$KEYCHAIN" > "$TMP/cert.pem"
else
  echo "1/3 gerando o certificado \"$NOME\" (assinatura de código, 10 anos)"
  cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NOME
[ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CNF
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
  # Senha descartável só para o transporte do .p12 até o chaveiro.
  SENHA_P12=$(openssl rand -hex 16)
  openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NOME" \
    -out "$TMP/falai.p12" -passout "pass:$SENHA_P12"
  echo "   importando no chaveiro de login (o codesign pode usar a chave)"
  passo security import "$TMP/falai.p12" -k "$KEYCHAIN" -P "$SENHA_P12" -T /usr/bin/codesign
fi

echo "2/3 confiando no certificado para assinar código"
echo "   o macOS abre uma janela pedindo a sua senha (ou Touch ID)"
passo security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"

echo "3/3 liberando a chave para o codesign sem perguntar a cada build"
echo "   digite a senha do Mac (a do chaveiro de login) quando o terminal pedir"
if ! passo security set-key-partition-list -S apple-tool:,apple:,codesign: -s -l "$NOME" "$KEYCHAIN" >/dev/null; then
  echo "   não deu; tudo bem: no primeiro build o macOS pergunta se o codesign pode usar a chave — clique em \"Sempre Permitir\"." >&2
fi

if (( SIMULAR )); then
  echo "Simulação: nada foi mudado no chaveiro."
  exit 0
fi
if security find-identity -v -p codesigning | grep -q "\"$NOME\""; then
  echo "Pronto: \"$NOME\" é uma identidade válida. O build-app.sh passa a assinar com ela."
else
  echo "A identidade \"$NOME\" não aparece como válida em 'security find-identity -v -p codesigning'." >&2
  echo "O Falaí continua funcionando com assinatura ad-hoc. Veja o certificado no Acesso às Chaves." >&2
  exit 1
fi
