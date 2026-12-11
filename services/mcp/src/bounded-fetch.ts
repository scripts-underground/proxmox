export class FetchStatusError extends Error {
  constructor(readonly status: number) { super(`Upstream HTTP ${status}`); }
}

async function readBytes(response: Response, signal: AbortSignal, maxBytes: number): Promise<Uint8Array> {
  if (!response.ok || signal.aborted || !response.body || Number(response.headers.get('content-length')) > maxBytes) {
    void response.body?.cancel().catch(() => {});
    if (!response.ok) throw new FetchStatusError(response.status);
    throw new Error('Upstream body unavailable or too large');
  }
  const reader = response.body.getReader();
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener('abort', cancel, { once: true });
  const chunks: Uint8Array[] = [];
  let received = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (signal.aborted) throw new Error('Upstream read aborted');
      if (done) break;
      received += value.byteLength;
      if (received > maxBytes) throw new Error('Upstream body too large');
      if (value.byteLength) chunks.push(value);
    }
  } catch (error) { cancel(); throw error; }
  finally { signal.removeEventListener('abort', cancel); reader.releaseLock(); }
  if (chunks.length === 1) return chunks[0];
  const bytes = new Uint8Array(received);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.byteLength; }
  return bytes;
}

type Read = (url: string, headers?: HeadersInit) => Promise<Uint8Array>;

// Scope one deadline over headers and complete bodies, including parallel reads
// that are useful only as a group. No response streams escape this boundary.
export async function withBoundedFetch<T>(fetcher: typeof fetch, timeoutMs: number, maxBytes: number,
  load: (read: Read) => Promise<T>): Promise<T> {
  const controller = new AbortController();
  const { signal } = controller;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error('Upstream deadline exceeded')), timeoutMs);
  });
  async function read(url: string, headers?: HeadersInit) {
    const response = await fetcher(url, { signal, headers });
    return readBytes(response, signal, maxBytes);
  }
  try { return await Promise.race([load(read), deadline]); }
  catch (error) { controller.abort(); throw error; }
  finally { if (timer !== undefined) clearTimeout(timer); }
}
