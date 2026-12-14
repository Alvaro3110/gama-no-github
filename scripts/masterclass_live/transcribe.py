#!/usr/bin/env python3
"""Transcreve um arquivo de áudio WAV usando faster-whisper e gera .txt e .md com timestamps."""

import argparse
import sys
import time
from pathlib import Path
from faster_whisper import WhisperModel


def format_ts(seconds: float) -> str:
    total = int(seconds)
    h = total // 3600
    m = (total % 3600) // 60
    s = total % 60
    return f"{h:02d}:{m:02d}:{s:02d}"


def main() -> None:
    script_dir = Path(__file__).resolve().parent
    default_output = script_dir / "output"

    parser = argparse.ArgumentParser(
        description="Transcreve áudio com faster-whisper (pt) em texto corrido e Markdown com timestamps."
    )
    parser.add_argument(
        "audio",
        type=Path,
        help="Caminho para o arquivo de áudio (ex: downloads/masterclass_live/audio.wav).",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        default=default_output,
        help=f"Diretório de saída (padrão: {default_output}).",
    )
    parser.add_argument(
        "--model",
        default="medium",
        help="Modelo faster-whisper (padrão: medium; ex: small, medium, large-v3).",
    )
    parser.add_argument(
        "--language",
        default="pt",
        help="Código do idioma (padrão: pt).",
    )
    args = parser.parse_args()

    if not args.audio.exists():
        print(f"Erro: arquivo de áudio não encontrado: {args.audio}", file=sys.stderr)
        sys.exit(1)

    args.output_dir.mkdir(parents=True, exist_ok=True)

    device = "cpu"
    compute_type = "int8"
    try:
        import ctranslate2

        if ctranslate2.get_cuda_device_count() > 0:
            device = "cuda"
            compute_type = "float16"
    except Exception:
        pass

    print(
        f"[Whisper] Carregando modelo '{args.model}' ({device}, {compute_type})...",
        flush=True,
    )
    t0 = time.time()
    model = WhisperModel(args.model, device=device, compute_type=compute_type)

    print(
        f"[Whisper] Transcrevendo '{args.audio}' (idioma: {args.language})...",
        flush=True,
    )
    segments, info = model.transcribe(
        str(args.audio),
        language=args.language,
        beam_size=5,
        vad_filter=True,
    )
    print(
        f"[Whisper] Duração detectada: {format_ts(info.duration)} ({info.duration:.1f}s) | "
        f"Idioma: {info.language} ({info.language_probability:.2%})",
        flush=True,
    )

    txt_path = args.output_dir / "transcricao_completa.txt"
    md_path = args.output_dir / "transcricao_timestamps.md"

    full_text_parts: list[str] = []
    md_lines: list[str] = [
        "# Transcrição — Masterclass Live\n",
        f"- **Arquivo:** `{args.audio.name}`",
        f"- **Duração:** `{format_ts(info.duration)}`",
        f"- **Modelo:** `faster-whisper` (`{args.model}`, `{device}/{compute_type}`)\n",
        "---\n",
    ]

    count = 0
    for seg in segments:
        text = seg.text.strip()
        if not text:
            continue
        ts = format_ts(seg.start)
        full_text_parts.append(text)
        md_lines.append(f"- **[{ts}]** {text}")
        count += 1
        if count % 25 == 0:
            print(f"  ... {count} segmentos transcritos (até [{ts}])", flush=True)

    txt_path.write_text("\n".join(full_text_parts) + "\n", encoding="utf-8")
    md_path.write_text("\n".join(md_lines) + "\n", encoding="utf-8")

    elapsed = time.time() - t0
    print(f"[Whisper] Concluído em {elapsed:.1f}s ({count} segmentos).", flush=True)
    print(f"  - Texto corrido: {txt_path}", flush=True)
    print(f"  - Com timestamps: {md_path}", flush=True)


if __name__ == "__main__":
    main()
