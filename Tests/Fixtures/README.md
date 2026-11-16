# Fixtures de áudio

Geradas por `scripts/gerar-fixtures.sh` (voz `Luciana` do `say`, pt-BR; `ffmpeg` converte para 16 kHz mono PCM s16). Nenhuma voz real. O script é idempotente (sobrescreve tudo) e não depende de arquivos externos: as frases estão copiadas nele.

| Arquivo | Conteúdo | Uso (testes de integração das Tasks 4/5) |
|---|---|---|
| `ifood.wav` | "quanto eu gastei no iFood em outubro" (~2,7 s) | transcrição curta; deve conter `ifood` |
| `silencio.wav` | 4 s de silêncio digital | VAD/transcrição não deve inventar texto |
| `ruido.wav` | 4 s de ruído branco baixo (`anoisesrc a=0.02`) | idem, com ruído |
| `longo.wav` | 12 frases distintas (~69,6 s), 0,8 s de silêncio entre elas | atravessa a janela de 30 s do Whisper |
| `longo.txt` | 12 palavras-chave, uma por frase, cada uma em exatamente uma frase: `ifood`, `caixinha`, `despesas`, `salário`, `relatório`, `etapa`, `fatura`, `fone`, `transporte`, `configuração`, `servidor`, `mensagem` | cada uma deve aparecer na transcrição de `longo.wav` |

## longo.wav

12 frases distintas, cada uma uma só vez, do `voz-benchmark/frases.tsv`: 08, 10, 12, 13, 19, 20 (as do brief) e 09, 11, 14, 04, 07, 18. Seis frases dariam só ~32 s; com doze o total passa de 35 s e atravessa a janela de 30 s do Whisper. Sem repetição, uma palavra-chave faltando na transcrição significa trecho perdido. O script confere que cada palavra-chave aparece em exatamente uma frase e que a duração é > 35 s (falha se não for). O silêncio das pontas de cada frase é aparado (`silenceremove`) antes de unir com 0,8 s de silêncio; nenhuma pausa interna passa de 1,2 s (`silencedetect=noise=-40dB:d=1.2` não reporta nada).
