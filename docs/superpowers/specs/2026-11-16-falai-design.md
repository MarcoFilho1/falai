# Falaí — ditado local para o Mac, plugável em outros apps

Data: 2026-11-16 · Autor do pedido: Marco · Nome "Falaí" (de "fala aí"; escolha do Claude). Repositório privado `MarcoFilho1/falai`.

## 1. Intenção

Marco fala com agentes (Claude Code, consultor do PoupAI) o dia todo e falar é mais rápido e fácil que digitar.
Ele quer **fala → texto**, nunca conversa por voz: ele fala, o app transcreve, o texto aparece onde ele está
digitando e **ele** decide enviar.

Duas formas de uso:

1. **Ditado em qualquer janela.** Com qualquer app em foco (terminal, navegador, editor), ele aperta um atalho,
   fala, e o texto final é inserido na janela em foco, sem copiar/colar.
2. **Motor reutilizável.** O mesmo motor serve outros apps. O primeiro é o overlay do consultor do PoupAI
   (app nativo do Mac), que passa a usar este motor em vez do reconhecedor da Apple.

Sucesso = Marco passa a ditar prompts para o Claude no dia a dia porque é mais rápido e confiável que digitar.

## 2. Objetivos, não-objetivos, anti-objetivos

**Objetivos**
- Transcrição 100% local, grátis, sem internet e sem API paga.
- Precisão é o critério nº 1 (ver benchmark, §5). Português do Brasil com termos técnicos em inglês
  ("merge", "branch main", "pull request", "PoupAI").
- Ver as palavras se formando enquanto fala, na ilha do notch (antes: "bolinha flutuante"; ver a decisão de 2026-11-16 na seção 7).
- Plugável: outros apps pedem "escuta e me manda o texto" e recebem texto parcial e final.

**Não-objetivos**
- Voz de saída / resposta falada. Conversa por voz. Enviar áudio para qualquer lugar.
- Comandos de voz ("apaga a última frase", "nova linha"), pelo menos na v1.
- Windows/Linux. iPhone.

**Anti-objetivos** (funciona tecnicamente mas é fracasso)
- **Perder um trecho do que foi dito sem avisar.** (O Whisper faz isso em áudio > 30 s sem corte nas pausas,
  visto no benchmark.) Melhor errar uma palavra do que sumir uma frase.
- Digitar lixo, rascunho ou correções letra a letra dentro da janela de outro app (no terminal isso pode
  disparar atalhos ou comandos).
- Apertar Enter por padrão (um erro de transcrição viraria comando executado).
- Exigir pagamento, conta ou internet.

## 3. Restrições

- Mac do Marco: Apple M5, 16 GB, macOS 26.4. Só precisa rodar nele (sem distribuição pública na v1).
- Sem Xcode na máquina, só Command Line Tools (o app do PoupAI é compilado assim, com SwiftPM + scripts
  `scripts/build-app.sh`; seguir o mesmo esquema). Assinatura ad-hoc.
- Memória: o modelo turbo ocupa ~1,6 GB carregado; o large ~3 GB. O Mac roda o PoupAI e outras coisas juntos.
- Permissões do macOS: Microfone; Acessibilidade (para inserir texto em outro app e ler a posição do cursor).
  Rebuild com assinatura ad-hoc pode fazer o macOS pedir as permissões de novo (já visto no PoupAI).
- Atalhos do PoupAI já usados: ⌃⌥Espaço (overlay) e ⌃⌥V (voz no overlay). Não colidir.

## 4. Abordagens consideradas (decisão do Marco: B)

| | Como | A favor | Contra |
|---|---|---|---|
| A. Biblioteca embutida | Motor vira um pacote Swift; cada app inclui | Simples; PoupAI independe de outro app | Modelo carregado em dobro na memória (1,6–3 GB cada); permissão de microfone por app; só apps Swift |
| **B. Serviço de voz local** ✅ | O app Falaí fica rodando com o modelo carregado; outros apps se conectam por uma conexão local e recebem parcial + final | Um modelo só na memória, uma permissão de microfone, qualquer app do Mac pode plugar | Mais trabalho: definir e proteger o protocolo |
| C. Sem integração | O ditado só digita; o PoupAI recebe como teclado | Zero trabalho no PoupAI | PoupAI não sabe que está ouvindo; sem "ouvindo…" nem texto ao vivo nele |

Marco escolheu **B** porque é o único em que "plugar em outro app" é de verdade.

Esclarecimento do Marco: para ditar em apps comuns (WhatsApp, terminal, navegador) **não é preciso plugar nada**
— clica na caixa de texto e fala; o ditado em qualquer janela resolve. Plugar serve só para apps que querem a
própria interface de voz, como o overlay do PoupAI.

## 5. Benchmark (feito em 2026-11-16, em `~/Desktop/things/voz-benchmark/`)

Concorrentes: Apple novo (SpeechAnalyzer/SpeechTranscriber, macOS 26), Whisper large-v3-turbo e Whisper
large-v3 via whisper.cpp (Metal). Apple antigo (SFSpeechRecognizer, o que o PoupAI usa) não rodou fora de um
app de verdade (permissão de fala não aparece para binário avulso).

Com a voz do Marco (3 gravações, 4–33 s):

| | Apple novo | Whisper turbo | Whisper large |
|---|---|---|---|
| "merge na branch main" | ❌ "mas na Abra" | ❌ "Brandt May" | ✅ |
| "destravar esse ponto" | ❌ "tratar" | ✅ | ✅ |
| frase de 33 s ("monitor") | ❌ "motor", mas completa | ✅ palavras, **perdeu um trecho** | ✅ palavras, **perdeu um trecho** |
| frase de 33 s **com corte nas pausas (VAD Silero)** | — | ✅ completa | ✅ completa |
| tempo (modelo carregado) | ~0,1–0,25 s | ~0,55 s curta / ~1,5 s 33 s | ~1 s curta / ~3,7 s 33 s |

Voz sintética (20 frases, só para validar o circuito): WER turbo 3,6%, large 4,4%, Apple 10,6%.

**Decisão do Marco:** Whisper **large-v3-turbo** por padrão; **large-v3** como opção nos ajustes.
Corte nas pausas (VAD) é obrigatório (anti-objetivo de perder trecho).

## 6. O que foi decidido pelo Marco

- Ativação por **atalho global**. Padrão: **apertar uma vez e parar sozinho no silêncio**. Opção nos ajustes:
  **segurar para falar** (solta = termina).
- **Ilha no notch** (ver §7) mostra as palavras se formando enquanto fala. **A janela em foco só
  recebe o texto final**, de uma vez (nada de digitar/apagar rascunho dentro do outro app).
- Depois de inserir: **por padrão só insere, não aperta Enter.** Opção nos ajustes: apertar Enter
  automaticamente.
- Motor: Whisper turbo (padrão) / large (opção).
- Arquitetura B (serviço de voz local).
- PoupAI: o overlay mostra "ouvindo…" e o texto ao vivo. (Já existe hoje com o motor da Apple em
  `apps/macos/Sources/PoupAI/Overlay/VoiceInput.swift` + `OverlayPanel.swift`: "Ouvindo… fale a sua pergunta",
  texto ao vivo no campo, envia sozinho após 2 s de silêncio. Muda o motor, não a tela.)

## 7. Propostas do Claude (Marco pode vetar ao ler)

- **App nativo Swift na barra de menu** (sem ícone no Dock), mesmo jeito de compilar do app do PoupAI.
- **Motor:** whisper.cpp embutido como biblioteca (foi o que o benchmark mediu; Metal no M5). VAD Silero
  (`ggml-silero-v5.1.2`, 0,9 MB) para cortar nas pausas. Modelos em `~/Library/Application Support/Falai/`.
- **Texto ao vivo com Whisper** (ele não é nativamente palavra-por-palavra): enquanto a pessoa fala, a cada
  ~1,5 s (era 1 s; Marco mudou em 2026-11-16 para gastar menos placa de vídeo) retranscrever o trecho atual (desde a última pausa); trechos já fechados por pausa ficam fixos e não
  mudam mais. **Texto final** = transcrição do áudio inteiro cortado nas pausas (pode corrigir a prévia). Se o
  final diferir da prévia, a ilha do notch mostra o final por ~1 s antes de sumir. Vale o que for medido: se o large
  não acompanhar no intervalo, a prévia usa o intervalo que der.
- **Velocidade do texto final:** meta ≤ 1 s entre o fim do silêncio e o texto aparecer (turbo). Para isso o
  final **não** retranscreve tudo: cada trecho fechado por pausa é transcrito uma vez, já durante a fala, e fica
  fixo; no fim só falta o último trecho. (Retranscrever tudo levaria ~3–5 s em fala longa.) O large pode passar
  dessa meta; aceitável por ser opção.
- **Instalação e uso diário:** igual ao app do PoupAI — app instalado num caminho fixo (`~/Library/Falai`),
  aberto no login por um LaunchAgent, atualizado por um script `atualizar.sh`. Assinado com um certificado
  próprio (autoassinado, criado uma vez) em vez de assinatura ad-hoc, para o macOS não pedir de novo Microfone e
  Acessibilidade a cada atualização. Build de desenvolvimento separado do instalado.
- **Fim por silêncio:** 1,5 s de silêncio depois de ter falado algo; 6 s se nada foi dito ainda (igual ao
  PoupAI). Ambos ajustáveis. Esc cancela (nada é inserido).
- **Atalho padrão:** ⌃⌥D ("ditado"), configurável. Não colide com ⌃⌥Espaço/⌃⌥V do PoupAI.
- **Inserção do texto:** colar via área de transferência + ⌘V simulado, e **restaurar o conteúdo anterior da
  área de transferência** logo depois. (Mais confiável com acentos e textos longos do que simular cada tecla;
  funciona em terminal, navegador e editores.) Se a janela em foco mudou durante a fala, insere onde o foco
  estiver no fim (é o comportamento esperado: "a janela em foco").
- **Onde aparece o texto ao vivo (decisão do Marco, 2026-11-16):** em vez de uma bolinha perto do cursor, uma
  cápsula preta no estilo "ilha dinâmica" cresce a partir do notch do MacBook e mostra "Ouvindo…", as palavras
  se formando (no máximo 2–3 linhas, as mais recentes) e o texto final; depois encolhe de volta. Em telas sem
  notch (monitor externo), a mesma cápsula aparece como pílula no topo central da tela da janela em foco
  (escolha do Claude). Aparece por cima de apps em tela cheia; com "Reduzir movimento", só aparece/some.
- **Vocabulário:** lista editável de termos (padrão: PoupAI, PR, merge, branch, develop, commit, pull request,
  overlay, iFood, caixinha) passada ao Whisper como dica inicial. Idioma fixo pt.
- **Memória:** modelo fica carregado enquanto o app está aberto; descarrega após 5 min sem uso (era 15; Marco mudou em 2026-11-16 após medir o consumo) e recarrega no
  próximo atalho (~1–2 s a mais nessa vez). Ajustável ("sempre carregado").
- **Histórico curto:** as últimas 20 transcrições no menu da barra, clicar = copiar. Serve para quando o texto
  caiu na janela errada. Guardado só no Mac. Nada de áudio é salvo.
- **Protocolo do serviço (decisão do Marco: só apps do Mac por enquanto):** socket local Unix em
  `~/Library/Application Support/Falai/falai.sock` (arquivo só do usuário, permissão 0600) — nenhum site do
  navegador alcança. Sem token e sem lista de origens. Mensagens JSON, uma por linha:
  - cliente → serviço: `start` (opções: modo silêncio/segurar, idioma), `stop` (termina e transcreve),
    `cancel`.
  - serviço → cliente: `listening`, `level` (volume 0–1, para animação), `partial` (texto ao vivo),
    `final` (texto final), `error` (motivo legível; os que existem: `ocupado`, `sem permissão de microfone`,
    `modelo não instalado`, `mensagem inválida`, `mensagem muito longa`, `o microfone parou de mandar áudio` —
    lista completa em `docs/protocolo.md`). Modelo ainda carregando não é erro: o primeiro trecho só demora 1–2 s a mais.
  - Um cliente por vez usa o microfone; outro pedido enquanto ocupado recebe `error: ocupado`.
  - Apps web ficam fora da v1. Se um dia entrarem, acrescenta-se uma porta separada com pareamento.
  - Quando um app cliente pede para ouvir, **a ilha do Falaí não aparece** (o cliente mostra a própria
    interface, como o overlay do PoupAI) e **o Falaí não insere texto em lugar nenhum** — só entrega ao cliente.
- **PoupAI:** `VoiceInput` ganha um segundo motor que fala com o serviço; se o serviço não estiver rodando ou
  recusar, cai para o reconhecedor da Apple atual (nada quebra). Comportamento do overlay fica igual (inclui
  enviar sozinho após o silêncio, que já é assim hoje). Interruptor em Ajustes do PoupAI.
- **Ordem de entrega:** (1) Falaí: ditado em qualquer janela, ponta a ponta; (2) serviço local (socket);
  (3) integração no PoupAI (PR no repositório do PoupAI, seguindo o fluxo de lá: branch → PR → merge do Marco).
- **Repositório:** `~/Desktop/things/falai`, GitHub privado `MarcoFilho1/falai`, fluxo git-flow (develop + PRs).

## 8. Deixado para quem construir

- Detalhes de UI da ilha do notch (antes "bolinha") e do menu (seguir a skill impeccable, como nas telas do PoupAI).
- Como embutir o whisper.cpp (submódulo, pacote SwiftPM, ou XCFramework) e como capturar o áudio
  (AVAudioEngine, 16 kHz mono).
- Estrutura do código, testes, nomes.
- Tela de primeira execução (baixar modelos, pedir permissões) — necessária, formato livre.
