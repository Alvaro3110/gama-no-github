#!/usr/bin/env bash
set -uo pipefail

URL="${1:-https://youtube.com/live/1ajGMXGiwsI}"
MODEL="${2:-medium}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
VENV_DIR="$REPO_ROOT/.venv"
DOWNLOAD_DIR="$REPO_ROOT/downloads/masterclass_live"
OUTPUT_DIR="$SCRIPT_DIR/output"
AUDIO_WAV="$DOWNLOAD_DIR/audio.wav"

mkdir -p "$DOWNLOAD_DIR" "$OUTPUT_DIR"

echo "============================================================"
echo "  Captura e Transcrição da Live do YouTube"
echo "  URL: $URL"
echo "  Downloads: $DOWNLOAD_DIR"
echo "  Saída da transcrição: $OUTPUT_DIR"
echo "============================================================"

# 1. Verificar ffmpeg
if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "[INFO] ffmpeg não encontrado. Tentando instalar via apt..."
  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get update && sudo apt-get install -y ffmpeg
  else
    echo "[ERRO] Instale o ffmpeg manualmente e rode o script novamente." >&2
    exit 1
  fi
fi

# 2. Criar .venv e instalar/atualizar yt-dlp e faster-whisper
if [ ! -d "$VENV_DIR" ]; then
  echo "[INFO] Criando ambiente virtual em $VENV_DIR..."
  if command -v uv >/dev/null 2>&1; then
    uv venv "$VENV_DIR"
  else
    python3 -m venv "$VENV_DIR"
  fi
fi

echo "[INFO] Instalando/atualizando yt-dlp e faster-whisper no .venv..."
if command -v uv >/dev/null 2>&1; then
  uv pip install --python "$VENV_DIR/bin/python" -U yt-dlp faster-whisper
else
  "$VENV_DIR/bin/pip" install --upgrade pip
  "$VENV_DIR/bin/pip" install -U yt-dlp faster-whisper
fi

YTDLP="$VENV_DIR/bin/yt-dlp"
VENV_PYTHON="$VENV_DIR/bin/python"

# Detectar JS runtime para yt-dlp (node caso deno não esteja disponível)
JS_ARGS=()
if ! command -v deno >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
  JS_ARGS=(--js-runtimes node --remote-components ejs:github)
fi

# Helper: encontrar o arquivo de mídia não vazio mais recente em DOWNLOAD_DIR
find_latest_media() {
  local f=""
  # Prioriza .mkv/.mp4 finalizados, depois .part caso Ctrl+C interrompa antes da renomeação
  f=$(find "$DOWNLOAD_DIR" -maxdepth 1 -type f \( -name "*.mkv" -o -name "*.mp4" \) -size +100k -printf "%T@ %p\n" 2>/dev/null | sort -nr | head -n 1 | cut -d' ' -f2-)
  if [ -z "$f" ]; then
    f=$(find "$DOWNLOAD_DIR" -maxdepth 1 -type f \( -name "*.mkv.part" -o -name "*.mp4.part" \) -size +100k -printf "%T@ %p\n" 2>/dev/null | sort -nr | head -n 1 | cut -d' ' -f2-)
  fi
  echo "$f"
}

cleanup_empty_parts() {
  find "$DOWNLOAD_DIR" -maxdepth 1 -type f \( -name "*.part" -o -name "*.ytdl" \) -size -100k -delete 2>/dev/null || true
}

USER_STOPPED=0
on_sigint() {
  USER_STOPPED=1
  echo ""
  echo "[INFO] Ctrl+C detectado! Aguardando o yt-dlp finalizar o arquivo para iniciar a transcrição..."
}
trap on_sigint INT

run_capture() {
  local label="$1"
  shift
  echo ""
  echo "[CAPTURA] Tentativa: $label"
  echo "[DICA] Pressione Ctrl+C UMA VEZ quando quiser encerrar a gravação e iniciar a transcrição."
  cleanup_empty_parts

  "$YTDLP" \
    "${JS_ARGS[@]}" \
    "$@" \
    -f "bv*+ba/b" \
    --merge-output-format mkv \
    -o "$DOWNLOAD_DIR/%(title)s_%(id)s.%(ext)s" \
    "$URL"
  local rc=$?

  # Se o usuário pediu Ctrl+C ou se já existe um arquivo de mídia válido (>100KB), encerrar tentativas
  local media
  media="$(find_latest_media)"
  if [ "$USER_STOPPED" -eq 1 ] || [ "$rc" -eq 130 ]; then
    USER_STOPPED=1
    return 0
  fi
  if [ "$rc" -eq 0 ] && [ -n "$media" ]; then
    return 0
  fi
  if [ -n "$media" ]; then
    echo "[INFO] Captura encerrada (código $rc), mas arquivo de mídia válido encontrado: $media"
    return 0
  fi
  echo "[AVISO] Tentativa '$label' falhou (código $rc). Tentando próximo fallback..."
  return 1
}

# 3. Sequência de captura com fallbacks automáticos:
#    - Com --live-from-start: sem cookies -> chrome -> firefox
#    - Sem --live-from-start: sem cookies -> chrome -> firefox
CAPTURED=0
if run_capture "desde o início (sem cookies)" --live-from-start; then
  CAPTURED=1
elif run_capture "desde o início (cookies do Chrome)" --live-from-start --cookies-from-browser chrome; then
  CAPTURED=1
elif run_capture "desde o início (cookies do Firefox)" --live-from-start --cookies-from-browser firefox; then
  CAPTURED=1
elif run_capture "a partir de agora (sem cookies)" ; then
  CAPTURED=1
elif run_capture "a partir de agora (cookies do Chrome)" --cookies-from-browser chrome; then
  CAPTURED=1
elif run_capture "a partir de agora (cookies do Firefox)" --cookies-from-browser firefox; then
  CAPTURED=1
fi

# Restaurar comportamento padrão do Ctrl+C para a fase pós-download
trap - INT

if [ "$CAPTURED" -ne 1 ]; then
  echo "[ERRO] Todas as tentativas de captura falharam." >&2
  exit 1
fi

MEDIA_FILE="$(find_latest_media)"
if [ -z "$MEDIA_FILE" ]; then
  echo "[ERRO] Nenhum arquivo de vídeo válido foi encontrado em $DOWNLOAD_DIR." >&2
  exit 1
fi

echo ""
echo "[OK] Arquivo gravado: $MEDIA_FILE ($(du -h "$MEDIA_FILE" | cut -f1))"

# 4. Extrair áudio em WAV 16kHz mono
echo "[AUDIO] Extraindo áudio WAV 16kHz mono para $AUDIO_WAV..."
ffmpeg -y -i "$MEDIA_FILE" -vn -acodec pcm_s16le -ar 16000 -ac 1 "$AUDIO_WAV"
echo "[OK] Áudio extraído: $AUDIO_WAV ($(du -h "$AUDIO_WAV" | cut -f1))"

# 5. Transcrever com faster-whisper
echo ""
echo "[TRANSCRIÇÃO] Iniciando faster-whisper (modelo: $MODEL, idioma: pt)..."
"$VENV_PYTHON" "$SCRIPT_DIR/transcribe.py" "$AUDIO_WAV" --output-dir "$OUTPUT_DIR" --model "$MODEL" --language pt

echo ""
echo "============================================================"
echo "  Tudo pronto!"
echo "  - Texto corrido:  $OUTPUT_DIR/transcricao_completa.txt"
echo "  - Com timestamps: $OUTPUT_DIR/transcricao_timestamps.md"
echo "============================================================"
