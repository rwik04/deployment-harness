import { postJsonModels, checkOk } from '../lib/http.js';
import { OCR_PATH_PREFIX, OCR_IMAGE_B64 } from '../config.js';

// OCR_IMAGE_B64 is resolved in config.js at init time so the OCR_IMAGE_PATH
// passed by the user is relative to the project root, not this scenario.

const OCR_PROMPTS = [
  '<image>\nFree OCR.',
  '<image>\nExtract all readable text from this document.',
  '<image>\nTranscribe the text in this image.',
];

function pick(list) {
  return list[Math.floor(Math.random() * list.length)];
}

// POST {OCR_PATH_PREFIX}/v1/ocr — single-image OCR (default prefix matches ALB:
// /ocr/deepseek/ocr → /v1/ocr at the service; nginx-only gateways use /ocr/deepseek).
// The DeepSeek wrapper proxies straight to the upstream service
// (deepseek_ocr_service.py::ocr_image). Latency is dominated by model
// inference time — on GPU this is ~1-5s per page, on CPU 30-60s.
//
// Why not /v1/ocr_with_boxes? Bounding-box mode is significantly slower
// and produces large response bodies (overlay_image_base64 is the
// re-rendered image), which bloats k6's memory footprint with no
// throughput-relevant signal. Use the dedicated bbox scenario when
// you need to benchmark that path.
export default function ocrScenario() {
  const body = {
    image_base64: OCR_IMAGE_B64,
    prompt: pick(OCR_PROMPTS),
    max_tokens: 2048,
    temperature: 0.0,
  };
  const res = postJsonModels(
    `${OCR_PATH_PREFIX}/v1/ocr`,
    body,
    'ocr',
    { timeout: '300s', tags: { step: 'ocr' } },
  );
  if (!checkOk(res, 'ocr.ocr')) return;

  // The service returns {success: bool, text: str, error: str|null, ...}.
  // A 200 with success=false still counts as a logical failure — the model
  // is up but the request couldn't be processed (bad image, OOM, etc.).
  try {
    const data = res.json();
    if (data && data.success === false) {
      console.warn(`[ocr.ocr] success=false error=${data.error}`);
    }
  } catch (_) {
    // Non-JSON body: already counted as an HTTP failure if status>=400.
  }
}

export const thresholds = {
  // p95 < 30s covers GPU latency for typical document images. Bump to 60s
  // if the deployment is CPU-only (DeepSeek-CPU compose profile).
  'http_req_duration{agent:ocr}': ['p(95)<30000'],
  'http_req_failed{agent:ocr}': ['rate<0.02'],
  'agent_latency{agent:ocr}': ['p(95)<30000', 'p(99)<60000'],
};
