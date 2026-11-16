# Falaí

Ditado local para o Mac: aperte um atalho, fale, e o texto entra na janela em foco. A transcrição é 100% local
(Whisper no Mac, com Metal), sem API paga: nenhum áudio ou texto sai do Mac e nenhum áudio é gravado em disco.
Também funciona como serviço de voz para outros apps do Mac (ex.: overlay do consultor do PoupAI).

Desenho: [docs/superpowers/specs/2026-11-16-falai-design.md](docs/superpowers/specs/2026-11-16-falai-design.md)

## Instalar

Precisa só das Command Line Tools (`xcode-select --install`), sem Xcode. macOS 14 ou mais novo.

1. **Certificado (uma vez só):**

   ```sh
   scripts/criar-certificado.sh
   ```

   Cria o certificado autoassinado "Falai Dev" no chaveiro de login e confia nele para assinar código. O macOS
   abre uma janela pedindo a senha (ou Touch ID) e depois o terminal pede a senha do chaveiro (a do Mac). Com ele,
   o macOS lembra Microfone e Acessibilidade entre atualizações. Sem ele o Falaí funciona igual, mas assinado
   "ad-hoc": as permissões podem ser pedidas de novo depois de cada atualização. `--simular` mostra os comandos
   sem mexer no chaveiro.

2. **Instalar:**

   ```sh
   scripts/instalar.sh
   ```

   Compila, copia para `~/Library/Falai/Falai.app`, liga o "abrir no login"
   (`~/Library/LaunchAgents/dev.marcofilho.falai.plist`) e abre o Falaí. O app fica em `~/Library/Falai`, e não no
   repositório, porque a privacidade do macOS não deixa um item de login ler `~/Desktop`.

3. **Conferir a assinatura:** `codesign -dv ~/Library/Falai/Falai.app 2>&1 | grep Authority` mostra
   `Authority=Falai Dev` (sem certificado aparece `Signature=adhoc`).

## Primeira execução e permissões

Na primeira abertura aparece a janela "Deixe o Falaí pronto", com três passos:

- **Microfone:** o macOS pergunta uma vez. Nada é gravado.
- **Acessibilidade:** para colar o texto no app em que você está. Ligue o Falaí em Ajustes do Sistema →
  Privacidade e Segurança → Acessibilidade; a janela atualiza sozinha.
- **Modelo de voz:** o Turbo (1,6 GB), baixado uma vez do Hugging Face; depois tudo funciona sem internet. Se ele
  já estiver no Mac, o Falaí copia.

A janela volta a abrir sozinha enquanto faltar o modelo. Se faltarem só as permissões e você escolher "Fazer
depois" (ou fechar a janela), ela não abre mais a cada login; o menu do Falaí tem **Permissões e modelo…** para
voltar a ela.

## Usar

- **Atalho:** ⌃⌥D (troque em Ajustes).
- **Apertar e parar no silêncio** (padrão): aperte, fale e pare; o texto entra 1,5 s depois de você ficar em
  silêncio (6 s se nada for dito). Apertar de novo encerra na hora. **Esc** descarta.
- **Segurar para falar:** segure o atalho enquanto fala; o texto entra quando você solta.
- **Teto de 5 minutos**, nos dois modos: com TV ou música ao fundo o silêncio pode nunca chegar (ou a tecla
  solta se perder); depois de 5 min ouvindo o Falaí para sozinho e entrega o que ouviu. Se o texto final travar
  por mais de 15 s, sai o que já estava pronto.
- **"Obrigado." sozinho:** o Whisper inventa "Obrigado."/"Tchau." no silêncio; o Falaí descarta essas frases
  soltas só quando quase não houve fala (menos de 0,5 s). Se você disse mesmo, entra.
- **A ilha:** enquanto ouve, uma ilha preta sai do notch (sem notch, uma pílula logo abaixo da barra de menus) mostra as barras do
  microfone e o texto ao vivo; o texto só entra na janela em foco no final. Avisos curtos aparecem nela (ex.:
  "Copiado — entrada protegida ativa": o texto fica na área de transferência e no histórico para colar à mão).
- **Entrada protegida:** num campo de senha o macOS liga a "entrada segura" e o Falaí não cola (só copia). Ela
  vale para o Mac inteiro enquanto algum app a mantém: com a entrada de teclado segura do Terminal ligada (menu
  Terminal, "Secure Keyboard Entry"), o Falaí só copia em qualquer app. Desligue essa opção no menu do Terminal
  se quiser que ele cole sozinho.
- **Espaço automático:** dois ditados seguidos no mesmo app (com menos de 2 min entre eles) ganham um espaço na
  frente do segundo, sem espaço antes de pontuação; o histórico guarda o texto como foi ditado.
- **Menu na barra** (ícone de onda): últimas transcrições (clique copia), Ajustes, Permissões e modelo, Sair.

## Ajustes

Atalho; modo (apertar e parar no silêncio ou segurar para falar); segundos de silêncio para parar; apertar Enter
depois de inserir; modelo (Turbo ou Large); quando tirar o modelo da memória (padrão 15 min parado); vocabulário
(nomes e siglas que o Whisper deve escrever do seu jeito); **Abrir no login**.

"Abrir no login" grava ou apaga o item de login; vale a partir do próximo login (o Falaí aberto agora continua
aberto). Só funciona no app instalado em `~/Library/Falai`; num build de desenvolvimento o interruptor fica
desligado. O item de login reabre o Falaí se ele cair, mas "Sair do Falaí" deixa fechado até o próximo login.

## Outros apps usando o Falaí

Outros apps do Mac pedem ao Falaí para ouvir e recebem o texto ao vivo e o final por um socket local
(`~/Library/Application Support/Falai/falai.sock`, só o seu usuário conecta). Mensagens, eventos e exemplos:
[docs/protocolo.md](docs/protocolo.md).

## Atualizar

```sh
~/Library/Falai/atualizar.sh
```

Puxa a `develop` do GitHub num clone só do Falaí (`~/Library/Falai/src`; criado na primeira vez), recompila e
reinicia o Falaí. Rodar duas vezes seguidas é seguro. Se houver um ditado ou um app usando o socket naquele
momento, ele avisa e sai sem mexer em nada: o Falaí mantém o arquivo
`~/Library/Application Support/Falai/ocupado` (com o PID dele) enquanto está ocupado, e o script confere esse
arquivo (um arquivo velho de um Falaí que caiu não conta). Se o "Abrir no login" estiver desligado, a atualização
respeita e só abre o app.

## Desenvolvimento

- `scripts/test.sh` — testes (swift-testing das Command Line Tools). Com os modelos:
  `FALAI_TEST_MODELS=<pasta com os .bin> scripts/test.sh`.
- `scripts/build-app.sh` — monta `build/Falai.app` (assina com "Falai Dev" se existir, senão ad-hoc).
- Um build de desenvolvimento (`open build/Falai.app`) usa os mesmos ajustes, a mesma pasta
  `~/Library/Application Support/Falai`, a mesma trava do socket e o mesmo atalho do Falaí instalado. Feche o
  instalado antes (menu → Sair do Falaí); senão o de desenvolvimento fica sem o socket e sem o atalho.
- `build/Falai.app/Contents/MacOS/Falai --log` — roda com diagnóstico no terminal. Flags de QA em
  `Sources/Falai/AppDelegate.swift` (`LaunchOptions`).
- Os scripts de instalação aceitam `FALAI_HOME`, `FALAI_LAUNCHAGENTS`, `FALAI_SUPPORT_DIR` e `FALAI_NO_LAUNCHCTL=1`
  para testar numa pasta temporária sem tocar na conta (ver `scripts/comum.sh`).
