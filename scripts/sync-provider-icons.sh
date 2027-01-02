#!/bin/bash
# Syncs official AI brand/provider icons from @lobehub/icons-static-png into menubar/assets/providers/{light,dark}/
# Downscales to crisp 64x64 Retina PNGs (~2-5KB each) for zero-network offline bundling inside PulseBar.app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/menubar/assets/providers"
BASE="https://unpkg.com/@lobehub/icons-static-png@latest"

mkdir -p "$OUT/light" "$OUT/dark"

# Format: canonical_key:light_lobe_name:dark_lobe_name
ICONS=(
  "antigravity:antigravity-color:antigravity-color"
  "claude:claude-color:claude-color"
  "anthropic:anthropic:anthropic"
  "codex:openai:openai"
  "openai:openai:openai"
  "copilot:githubcopilot:githubcopilot"
  "gemini:gemini-color:gemini-color"
  "deepseek:deepseek-color:deepseek-color"
  "cursor:cursor:cursor"
  "windsurf:windsurf:windsurf"
  "cline:cline:cline"
  "opencode:opencode:opencode"
  "kiro:kiro:kiro"
  "trae:trae-color:trae-color"
  "qwen:qwen-color:qwen-color"
  "kimi:kimi-color:kimi-color"
  "moonshot:moonshot:moonshot"
  "zhipu:zhipu-color:zhipu-color"
  "minimax:minimax-color:minimax-color"
  "doubao:doubao-color:doubao-color"
  "grok:grok:grok"
  "xai:xai:xai"
  "meta:meta-color:meta-color"
  "mistral:mistral-color:mistral-color"
  "perplexity:perplexity-color:perplexity-color"
  "cohere:cohere-color:cohere-color"
  "ollama:ollama:ollama"
  "openrouter:openrouter:openrouter"
  "lmstudio:lmstudio:lmstudio"
  "groq:groq:groq"
  "together:together-color:together-color"
  "fireworks:fireworks-color:fireworks-color"
  "siliconcloud:siliconcloud-color:siliconcloud-color"
  "bedrock:bedrock-color:bedrock-color"
  "vertexai:vertexai-color:vertexai-color"
  "azure:azure-color:azure-color"
  "huggingface:huggingface-color:huggingface-color"
  "v0:v0:v0"
  "replit:replit-color:replit-color"
  "poe:poe-color:poe-color"
  "stepfun:stepfun-color:stepfun-color"
  "baichuan:baichuan-color:baichuan-color"
  "yi:yi-color:yi-color"
  "google:google-color:google-color"
)

fetch_one() {
  local key="$1" l_name="$2" d_name="$3"
  local l_out="$OUT/light/${key}.png"
  local d_out="$OUT/dark/${key}.png"
  if [ ! -f "$l_out" ]; then
    if curl -sfL --max-time 8 "$BASE/light/${l_name}.png" -o "$l_out.tmp" 2>/dev/null; then
      sips -Z 64 "$l_out.tmp" >/dev/null 2>&1 && mv "$l_out.tmp" "$l_out"
    else
      rm -f "$l_out.tmp"
    fi
  fi
  if [ ! -f "$d_out" ]; then
    if curl -sfL --max-time 8 "$BASE/dark/${d_name}.png" -o "$d_out.tmp" 2>/dev/null; then
      sips -Z 64 "$d_out.tmp" >/dev/null 2>&1 && mv "$d_out.tmp" "$d_out"
    else
      rm -f "$d_out.tmp"
    fi
  fi
}

# Fetch in parallel (8 concurrent jobs)
running=0
for spec in "${ICONS[@]}"; do
  IFS=':' read -r key l_name d_name <<< "$spec"
  fetch_one "$key" "$l_name" "$d_name" &
  running=$((running + 1))
  if [ "$running" -ge 8 ]; then
    wait
    running=0
  fi
done
wait

echo "Synced $(ls "$OUT/light"/*.png 2>/dev/null | wc -l | tr -d ' ') light + $(ls "$OUT/dark"/*.png 2>/dev/null | wc -l | tr -d ' ') dark provider icons ($(du -sh "$OUT" | awk '{print $1}'))"
