# Fixtures de áudio

Geradas por `scripts/gerar-fixtures.sh` (voz `Luciana` do `say`, pt-BR; `ffmpeg` converte para 16 kHz mono PCM s16). Nenhuma voz real. O script é idempotente (sobrescreve tudo) e não depende de arquivos externos: as frases estão copiadas nele.

| Arquivo | Conteúdo | Uso (testes de integração das Tasks 4/5) |
|---|---|---|
| `ifood.wav` | "quanto eu gastei no iFood em outubro" (~2,7 s) | transcrição curta; deve conter `ifood` |
| `silencio.wav` | 4 s de silêncio digital | VAD/transcrição não deve inventar texto |
| `ruido.wav` | 4 s de ruído branco baixo (`anoisesrc a=0.02`) | idem, com ruído |
| `longo.wav` | 12 frases (~65 s), 0,8 s de silêncio entre elas | atravessa a janela de 30 s do Whisper |
| `longo.txt` | palavras-chave, uma por frase: `ifood`, `caixinha`, `despesas`, `salário`, `relatório`, `etapa` | cada uma deve aparecer na transcrição de `longo.wav` |

## longo.wav

Frases 08, 10, 12, 13, 19 e 20 do `voz-benchmark/frases.tsv`. As seis juntas dão cerca de 32 s, abaixo dos 35 s exigidos, então a sequência é repetida duas vezes (`REPETICOES=2` no script). As palavras-chave de `longo.txt` continuam válidas (cada uma aparece duas vezes). O silêncio das pontas de cada frase é aparado (`silenceremove`) antes de unir com 0,8 s de silêncio; nenhuma pausa interna passa de 1,2 s (`silencedetect=noise=-40dB:d=1.2` não reporta nada).
