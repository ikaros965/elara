# External providers

> Every limit, price and privacy term on this page is a snapshot from December 2026, collected for one setup. Providers change them often; the live links win.

This setup talks to a handful of external services. This page lists each one: what it's for, how to sign up, limits, key handling, what happens when a limit is hit, and what the free tier means for your privacy.

> **Every number below was verified on 2026-12-20. Check the live link before relying on it.** Free tiers change often, sometimes without notice. Where a figure comes from our own observation or a third party rather than the provider's documentation, it says so.

> ⚠️ **Privacy, read first.** Several free tiers let the provider keep, review or train on what you send:
> - **Google Gemini (free/unpaid use):** human reviewers may read your prompts and responses, and Google uses them to improve its products. **If your assistant handles personal data, enable billing on the Google Cloud project so the paid terms apply.** Paid use is not used to improve products; prompts are logged only for a limited time for abuse detection.
> - **NVIDIA hosted API (free trial):** prompts and outputs are used to improve NVIDIA products, *including AI models*. The terms forbid sending personal data, and the trial is for testing only, not production.
> - The chat model sees everything the assistant reads, **including OCR text and extracted PDF text**. Choose the main model with that in mind.

## How the model chain uses these providers

| Role | Provider | Model (example) | When it's used |
|---|---|---|---|
| Primary chat model | Google Gemini API | Gemini Flash-Lite | Every turn, unless it fails |
| Fallback 1 | NVIDIA NIM | Nemotron Super VL | Gemini errors or times out |
| Fallback 2 | Z.ai (international) | GLM-4.5-Flash (free, thinking off) | Fallback 1 fails |
| Fallback 3 | NVIDIA NIM | MiniMax | Fallback 2 fails |
| Speech-to-text (voice notes) | Groq | whisper-large-v3-turbo | Inbound voice notes |
| Text-to-speech (voice replies) | Microsoft Edge online TTS | Neural voices | Replying to a voice note |
| Web search | Tavily | Search API | `web_search` tool |
| Chat channel | Telegram Bot API | — | All messages |
| Scanned PDFs | **Local OCR** (no API) | ocrmypdf + tesseract | PDFs without a text layer |

OpenClaw moves to the next model on errors, timeouts and HTTP 429. Some provider errors are classed as "your request is malformed" and do **not** trigger a fallback, so test the chain end to end and monitor it (for example with an hourly real completion probe).

---

## Telegram Bot API (via @BotFather)
- **Used for:** the chat channel (text, voice notes, photos, documents).
- **Sign up:** in the Telegram app, message [@BotFather](https://t.me/BotFather) → `/newbot`.
- **Key:** BotFather gives you the **bot token**. Restrict the bot to your own user ID (OpenClaw: `channels.telegram.dmPolicy: "allowlist"`).
- **Limits** ([Bot FAQ](https://core.telegram.org/bots/faq)): about **1 message/second per chat**, **20 messages/minute per group**, and about **30 messages/second** for bulk sending. Telegram calls these approximate. Over the limit you get HTTP 429 with `retry_after`. *Verified 2026-12-20, check live.*
- **Expiry:** tokens don't expire. **Rotate** in BotFather: pick your bot → *API Token* → *Revoke current token*. The old token stops working immediately, so update your config and restart right away. Only one process may poll a token at a time.
- **When the limit is hit:** the message is retried after `retry_after`. There's no fallback channel.
- **Privacy:** bot chats are Telegram *cloud chats* (not end-to-end encrypted). Telegram's servers carry everything you and the bot exchange. See the [Telegram privacy policy](https://telegram.org/privacy).

## NVIDIA NIM (build.nvidia.com API catalog)
- **Used for:** Nemotron and MiniMax models (fallbacks; a planned primary once the hosted endpoints are stable).
- **Sign up:** [build.nvidia.com](https://build.nvidia.com), a free NVIDIA Developer Program account.
- **Key:** build.nvidia.com → your profile menu (top right) → **API Keys** → *Generate API Key* (`nvapi-…`).
- **Limits:** per model, and **not published**. Your own limits are shown in your account. Many users report about **40 requests/minute** on the free tier, but NVIDIA hasn't confirmed that number. NVIDIA staff say the old credit system was replaced by rate limits for trial use, and that free personal accounts won't get manual increases ([NVIDIA developer forum](https://forums.developer.nvidia.com/t/nvidia-nim-faq/300317)). *Verified 2026-12-20, check live.*
- **Expiry:** no expiry policy is documented for build.nvidia.com keys. Check the **API Keys** page for an expiry date on your key, and note it (see "Key expiry reminders" below). NGC personal keys let you pick an expiry, including "Never Expire".
- **When the limit is hit or a model is degraded:** 429 or 5xx means OpenClaw falls back to the next model. **Caveat:** a degraded hosted function has returned **HTTP 400** ("DEGRADED function cannot be invoked"), which OpenClaw treated as a malformed request and did **not** fail over from. Don't put two models from the same NVIDIA backend next to each other in the chain.
- **Privacy, quoted from the [NVIDIA API Trial Terms of Service](https://assets.ngc.nvidia.com/products/api-catalog/legal/NVIDIA%20API%20Trial%20Terms%20of%20Service.pdf)** (PDF dated 2025-10-08; *verified 2026-12-20, check live*):
  > §1.2 "NVIDIA will provide you access to the API Service for limited trial purposes only and without use of the API Service or Generated Content in production."
  >
  > "Unless you purchase a Subscription from NVIDIA or a Service Provider (as applicable), you may only use the API Service for internal testing and evaluation purposes, not in production."
  >
  > §2.6 You agree not to "include any confidential information, controlled or sensitive data, including protected health information, personal data (unless expressly permitted by an API Service), payment card industry information or sensitive human subject research…"
  >
  > §3.3 "NVIDIA will collect the following data, without identifying specific users, to operate and improve the API Services and other products and services: … (iv) User Content and Generated Content to improve NVIDIA products and services, including AI models. Your use of the API Services will be logged for security, fraud or abuse monitoring and shared with third party service providers for this purpose."
  >
  > §4.3 "Unless expressly permitted by an API Service, you will not upload any personal information relating to an identifiable individual, financial, health or governmental information…"

  **In short: the free NVIDIA endpoints are for testing. Don't send personal data, and assume your prompts are kept and used for training.**

## Google Gemini API (Google AI Studio)
- **Used for:** the primary chat model (a Flash-Lite class model).
- **Sign up:** [aistudio.google.com](https://aistudio.google.com) with a Google account.
- **Key:** AI Studio → **Get API key**. New keys are "auth keys". Google says the Gemini API will **reject old "standard" keys from September 2026**, so migrate if you have an old key ([API key docs](https://ai.google.dev/gemini-api/docs/api-key)).
- **Limits** ([rate limits](https://ai.google.dev/gemini-api/docs/rate-limits)): measured as requests/minute (RPM), tokens/minute (TPM) and **requests/day (RPD)**. Limits apply **per Google Cloud project, not per key**, and **RPD resets at midnight Pacific time**. The free-tier numbers per model change often, so read **your** project's current limits at [aistudio.google.com/rate-limit](https://aistudio.google.com/rate-limit). *Verified 2026-12-20, check live.*
- **Expiry:** no inactivity expiry is documented. Google blocks leaked keys automatically.
- **When the limit is hit:** HTTP 429. Its error body may be empty, and no rate-limit headers are returned. OpenClaw then falls back to the next model in the chain.
- **Privacy ([Gemini API Additional Terms](https://ai.google.dev/gemini-api/terms); verified 2026-12-20, check live):**
  - **Unpaid services** (AI Studio and the free API quota): human reviewers may read, annotate and process your inputs and outputs, and Google uses them to improve its products. Google says not to submit sensitive, confidential or personal information to unpaid services.
  - **Paid services:** prompts and responses aren't used to improve products. They're logged for a limited period, only to detect policy violations and for legally required disclosures.
  - Per Google's terms, **activating a Cloud Billing account makes all Gemini API use count as paid** for data-use purposes. Users in the EEA, Switzerland and the UK get the paid data terms on all use. Check the live terms for your region.

## OpenRouter
- **Used for:** not used in this template. We removed it because its shared `:free` pool returned frequent 429s. The notes stay for anyone who wants it as an extra fallback.
- **Sign up:** [openrouter.ai](https://openrouter.ai). **Key:** openrouter.ai → *Settings → API Keys*.
- **Limits** ([limits docs](https://openrouter.ai/docs/api-reference/limits)): `:free` models are capped at **20 requests/minute**. Daily cap: **50 requests/day** if you've bought less than 10 credits, **1,000/day** after buying at least 10 credits. The **daily counter resets at midnight UTC**. Popular free models are also rate-limited by the upstream provider (429s at peak times), even when you're under your own cap. *Verified 2026-12-20, check live.*
- **Expiry:** no default expiry. You can set a credit limit per key.
- **When the limit is hit:** HTTP 429, and OpenClaw falls back to the next model. In practice the free pool for popular models is often busy, so don't rely on a `:free` model as your only fallback.
- **Privacy ([privacy & logging](https://openrouter.ai/docs/guides/privacy/logging)):** OpenRouter itself doesn't train on your prompts and doesn't keep them unless you opt in to logging. **Free models may route to providers that train on or publish prompts.** Set your data policy under *Settings → Privacy* (there are separate switches for free and paid models), or use Zero Data Retention routing for sensitive work.

## Z.ai (international platform)
- **Used for:** fallback 2, `glm-4.5-flash` (free). It sits between two NVIDIA-hosted models so that neighbouring fallbacks don't share a backend.
- **Sign up:** [z.ai](https://z.ai) (international platform, operated from Singapore). **Key:** z.ai → *API Keys*.
- **API:** OpenAI-compatible at `https://api.z.ai/api/paas/v4`.
- **Limits:** official numbers for the free Flash models aren't published; your console shows your account's rate limits. Third-party listings claim anything from "1 concurrent request" to "~1 req/s, ~1,000/day", so treat them as unverified. *Verified 2026-12-20/22, check live.*
- **Our measurements (2026-12-22, free tier, from a small VM):**
  - `glm-4.7-flash`: **5 of 7 tool-call requests failed** with HTTP 429, error code `1305` ("The service may be temporarily overloaded"). That means the shared free capacity is saturated, not your own quota. A full agent turn took 345 s with retries, so it isn't usable as a fallback.
  - `glm-4.5-flash`: **6 of 6** tool calls OK (6–20 s), and **8 of 8** ~9k-token prompts OK with thinking off. Time to first token was 2–16 s for 6 of the 8, but **2 of 8 waited 88–104 s** (queueing). An agent brain-check turn took 30 s. With Gemini and the first fallback deliberately broken, it answered in 20 s.
  - It's a **reasoning model**. With reasoning on, it thinks silently before streaming anything, and that tripped OpenClaw's idle timeout. Send `thinking: {"type": "disabled"}` (OpenClaw: model `params`) to get prompt, content-only replies.
- **Expiry:** none shown. Note it in your expiry list anyway.
- **When the limit is hit / it's overloaded:** HTTP 429 (`1305`) moves OpenClaw on to the last fallback. Because about 1 in 4 large prompts waited 88–104 s for the first token, this provider's timeout is set to **120 s** (only for Z.ai; the last fallback keeps a short timeout), so slow answers finish instead of being cut off. Worst case, when the primary and fallback 1 are both down: up to ~2 minutes before a reply.
- **Privacy ([privacy policy](https://docs.z.ai/legal-agreement/privacy-policy), [terms](https://docs.z.ai/legal-agreement/terms-of-use)):** the consumer privacy policy doesn't cover API content. API use falls under a separate Data Processing Addendum for API services, which we couldn't read, so its training and retention terms are **unverified**. Press reports mention a planned "no data retention" option. Until you've read the API addendum yourself, treat Z.ai like the other free tiers: **no personal or sensitive data.**

## ModelScope API-Inference (researched, not used)
- **What:** free OpenAI-compatible inference for popular open models at `api-inference.modelscope.cn/v1` (international site: modelscope.ai).
- **Limits (third-party sources; verified 2026-12-22, check live):**
  - **2,000 calls/day per user**, resetting at **midnight UTC+8**; over the limit returns 429.
  - Per-model caps are reported inconsistently (200 or 500/day).
  - The model list follows community popularity (Qwen, DeepSeek and GLM families have been listed). Not every listed model works for chat.
- **Account:** the free inference tier needs an **Alibaba Cloud account binding plus verification**. Several guides say a **Chinese phone number** is needed in practice. We couldn't confirm whether an international Alibaba Cloud account with real-name verification is enough.
- **Why we don't use it:** the uncertain eligibility for non-Chinese accounts, plus unknown data terms for the free tier.

## Groq
- **Used for:** speech-to-text for voice notes (`whisper-large-v3-turbo`). Tested and **not** used as a chat fallback, because the free tier's tokens-per-minute cap is smaller than one typical agent prompt.
- **Sign up:** [console.groq.com](https://console.groq.com) (no card needed). **Key:** console → *API Keys*.
- **Limits** ([rate limits](https://console.groq.com/docs/rate-limits)): per organisation and per model. Your exact limits are on the console's *Limits* page. Our own observation on 2026-12-20 (response headers, free tier) for tool-calling chat models was **100 requests/day and 8,000 tokens/minute**; a 9k-token request was rejected with 413 or 429. Whisper limits are counted in audio seconds per hour/day. *Verified 2026-12-20, check live.*
- **Expiry:** none documented.
- **When the limit is hit:** HTTP 429, and the voice note can't be transcribed. There's no STT fallback in this setup; the assistant says so.
- **Privacy ([Your data](https://console.groq.com/docs/your-data), [privacy policy](https://groq.com/privacy)):** Groq says it doesn't retain inference request data by default. Zero Data Retention can be switched on in *Data Controls*. Some third-party summaries mention up to 30-day temporary logs for abuse investigation, so check the live page.

## Tavily
- **Used for:** web search (`web_search`).
- **Sign up:** [app.tavily.com](https://app.tavily.com). **Key:** the dashboard.
- **Limits** ([API credits](https://docs.tavily.com/documentation/api-credits), [pricing](https://www.tavily.com/pricing)): the free **Researcher** plan gives **1,000 API credits per month** (a basic search costs 1 credit). Credits reset monthly; check the reset date in your dashboard. Unused credits don't roll over, according to third-party summaries. The `/usage` endpoint reports used/limit and doesn't consume credits (our observation 2026-12-20). *Verified 2026-12-20, check live.*
- **Expiry:** none documented.
- **When the limit is hit:** searches fail until the reset or an upgrade. OpenClaw doesn't fall back when a search provider is explicitly selected. Monitor usage (we check every 6 h and warn at 800).
- **Privacy:** we couldn't find a retention statement in the docs. Read [tavily.com/privacy](https://tavily.com/privacy). Keep queries generic; no personal details in search terms.

## Microsoft Edge online TTS (no key)
- **Used for:** spoken replies to voice notes (OpenClaw's bundled `microsoft` speech provider, via `node-edge-tts`).
- **Sign up / key:** none.
- **Limits:** OpenClaw's docs describe it as "a public web service without a published SLA or quota — treat it as best-effort". It connects to `api.msedgeservices.com` (synthesis) and `speech.platform.bing.com` (voice list); allow both if you filter outbound traffic. *Verified 2026-12-20, check live.*
- **When it fails:** the voice reply can't be produced. For a supported service with an SLA, use Azure Speech (paid, needs a key).
- **Privacy:** the text being spoken is sent to Microsoft. There are no published service terms for this endpoint, so treat it like any free public web service.

## Local OCR for scanned PDFs (no API)
- **Used for:** PDFs that have no text layer (scans, photos of documents). Text PDFs don't need it, because OpenClaw extracts their text itself.
- **How:** [`ocrmypdf`](https://ocrmypdf.readthedocs.io) with [`tesseract`](https://github.com/tesseract-ocr/tesseract) and language packs (e.g. `eng`, `ara`), run locally by a small user-level service when a PDF arrives. It writes a `.txt` file the assistant can read and a `.status` line with counts only. OCR text is deleted after 30 days.
- **Cost:** no account and no key. Roughly 10–30 s and a few hundred MB of temporary RAM per page on a small VM. **No AI model sees the page images.** The resulting text still goes to the chat model when the assistant reads it.
- **Security:** the OCR tools parse untrusted files. This is acceptable **only because the assistant accepts media from its owner alone** (DM allowlist). Revisit if that ever changes.

---

## Key hygiene
- Never commit keys. Keep them out of the main config (OpenClaw SecretRefs with a `file` or `env` provider) and out of backups.
- Note each key's **expiry date** (never the value) and get a reminder 14 days before.
- After any exposure (a config backup shared, a key pasted in chat), **rotate**: create the new key, switch the assistant to it, verify, then revoke the old one.
