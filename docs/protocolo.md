# Protocolo do serviço de voz do Falaí

Outros apps do Mac (o primeiro é o PoupAI) pedem ao Falaí para ouvir o microfone e recebem o texto ao vivo e o
texto final. O Falaí usa o mesmo modelo que já está na memória para o atalho; o app cliente mostra a própria
interface. Durante uma sessão de cliente o Falaí **não mostra a ilha, não cola texto em lugar nenhum e não grava
no histórico**: o texto vai só para o cliente.

## Conexão

- Socket Unix local (`SOCK_STREAM`): `~/Library/Application Support/Falai/falai.sock`.
- O arquivo tem permissão `0600` e a pasta `0700`: só o seu usuário conecta. Não há porta TCP, token nem lista de
  origens; nenhum site do navegador alcança o socket.
- O socket existe enquanto o Falaí está aberto. Se a conexão falhar (`ENOENT` ou `ECONNREFUSED`), o Falaí está
  fechado: o cliente deve usar outro reconhecedor (o PoupAI cai para o da Apple).
- Vários clientes podem ficar conectados; só um por vez usa o microfone.
- Um Falaí só atende por vez: uma trava (`flock`) em `falai.lock`, ao lado do socket, impede dois de abrirem
  juntos. Um socket velho (de um Falaí que morreu) só é apagado se ninguém responder nele.
- No código do Falaí, `SocketServer.stop()` precisa ser chamado antes de soltar o servidor (o app faz isso ao
  sair): ele cancela a sessão do cliente, fecha as conexões e apaga o socket.

## Formato

- Uma mensagem JSON por linha, terminada em `\n`, em UTF-8. O campo `type` vem primeiro.
- Campos desconhecidos são ignorados (espaço para opções futuras). `type` desconhecido, JSON inválido ou UTF-8
  inválido → `{"type":"error","message":"mensagem inválida"}`, e a conexão continua.
- Linha com mais de 64 KB → a sessão desse cliente, se houver, é cancelada na hora;
  `{"type":"error","message":"mensagem muito longa"}` e o Falaí fecha a conexão (em até 1 s, mesmo que o cliente
  não leia).
- Linhas vazias e `\r\n` são aceitos.

## Cliente → Falaí

| Mensagem | O que faz |
|---|---|
| `{"type":"start"}` | Começa a ouvir no modo dos Ajustes do Falaí. |
| `{"type":"start","mode":"toggleUntilSilence"}` | Começa a ouvir e para sozinho no silêncio (1,5 s depois de falar; 6 s se nada for dito; valores dos Ajustes). |
| `{"type":"start","mode":"holdToTalk"}` | Começa a ouvir e só para com `stop` (o silêncio não encerra). |
| `{"type":"stop"}` | Para de ouvir; o que já foi dito ainda vira `final`. |
| `{"type":"cancel"}` | Para e descarta tudo; **não** vem `final`. |

`stop` e `cancel` sem sessão são ignorados. Fechar a conexão no meio é o mesmo que `cancel`.

Nos dois modos há um teto de 5 min ouvindo (uma TV ao fundo nunca vira silêncio; um `stop` que se perdeu): passado
isso, o Falaí para de ouvir sozinho e manda o `final` com o que ouviu. Se o texto final demorar mais de 15 s depois
de parar de ouvir, sai um `error` ("O texto final demorou demais; saiu o que já estava pronto.") e logo depois o
`final` com os trechos já transcritos.

## Falaí → cliente

| Mensagem | Quando |
|---|---|
| `{"type":"listening"}` | O microfone abriu. |
| `{"type":"level","value":0.4}` | Volume 0–1 (RMS do bloco), até 20 por segundo, para animação. |
| `{"type":"partial","text":"quanto eu gastei"}` | Texto ao vivo. Cada `partial` substitui o anterior inteiro. |
| `{"type":"final","text":"Quanto eu gastei no iFood em outubro."}` | Texto final. **Encerra a sessão.** Vazio (`""`) se nada foi dito. |
| `{"type":"error","message":"ocupado"}` | Ver abaixo. |

### Erros

- **Antes de `listening`**: o `start` foi recusado e não há sessão. Textos fixos (o cliente pode comparar):
  - `ocupado` — outro cliente está ouvindo (ou começando), ou o ditado do próprio Falaí pelo atalho está ativo.
  - `sem permissão de microfone` — o usuário negou o microfone ao Falaí. Se a permissão ainda não foi decidida,
    o Falaí pede uma vez (o aviso do macOS aparece em nome do Falaí) e segue conforme a resposta.
  - `modelo não instalado` — falta o modelo do Whisper ou o VAD; abra o Falaí para baixar.
  - Outros (microfone não abriu, por exemplo) chegam com uma frase em pt-BR.
- **Depois de `listening`**: aviso; a sessão continua e o `final` ainda vem com o que deu para salvar. Exemplos:
  um trecho que não transcreveu, o microfone desconectado, `o microfone parou de mandar áudio` (o Falaí para de
  ouvir sozinho depois de 3 s sem áudio — 5 s antes do primeiro áudio, porque um microfone Bluetooth demora a
  começar — e entrega o que já foi dito).

Regra simples para o cliente: **uma sessão termina com `final`** (ou com o `cancel`/desconexão do próprio
cliente); um `error` antes de `listening` quer dizer "não começou".

## Enquanto um cliente ouve

- O atalho do Falaí (⌃⌥D) não começa um ditado: a ilha mostra "Microfone em uso por outro app".
- O ícone do Falaí na barra de menus fica cheio (o mesmo do ditado), para o usuário saber que o microfone está aberto.
- O modelo não é descarregado por inatividade e mudanças de Ajustes (atalho, modelo) esperam a sessão acabar.

## Exemplo de sessão completa

`>` = cliente → Falaí, `<` = Falaí → cliente.

```
> {"type":"start","mode":"toggleUntilSilence"}
< {"type":"listening"}
< {"type":"level","value":0.012}
< {"type":"level","value":0.083}
< {"type":"partial","text":"Quanto eu gasto?"}
< {"type":"level","value":0.071}
< {"type":"partial","text":"Quanto eu gastei no iFood"}
< {"type":"level","value":0.004}
< {"type":"final","text":"Quanto eu gastei no iFood em outubro."}
```

A conexão continua aberta: o cliente pode mandar outro `start` ou fechar.

Recusado porque outro app está ouvindo:

```
> {"type":"start"}
< {"type":"error","message":"ocupado"}
```

Cancelado pelo cliente (sem `final`):

```
> {"type":"start","mode":"holdToTalk"}
< {"type":"listening"}
< {"type":"partial","text":"Guardei duzentos"}
> {"type":"cancel"}
```

## Testar no terminal

Com o Falaí aberto:

```
swift run falai-ouvir             # modo dos Ajustes; Enter termina, Ctrl+C cancela
swift run falai-ouvir --segurar   # só termina com Enter
```

A prévia aparece na mesma linha e o final numa linha nova. `nc -U ~/Library/Application\ Support/Falai/falai.sock`
também serve para digitar as mensagens à mão.

Só para QA (sem microfone): `Falai --servico-arquivo <wav>` liga só o serviço, e cada cliente ouve o arquivo no
ritmo de um microfone em vez do microfone. Com `FALAI_SUPPORT_DIR=/tmp/x` o socket vai para `/tmp/x/falai.sock`
(lá precisa existir `models/`, por exemplo um link para os modelos de verdade), sem tocar no Falaí do dia a dia.
