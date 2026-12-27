/** Fetches one of the page's own packed files and unpacks it. */
export async function unpacked(file: string): Promise<ArrayBuffer> {
  const { ok, status, body } = await fetch(file);
  if (!ok || !body) throw new Error(`${file}: ${status}`);
  return new Response(body.pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
}

/** Loads each file once. One that failed can be asked for again. */
export function once<Loaded>(read: (data: ArrayBuffer) => Loaded) {
  const loaded = new Map<string, Promise<Loaded>>();
  return (file: string): Promise<Loaded> => {
    if (!loaded.has(file)) {
      const loading = unpacked(file).then(read);
      loading.catch(() => loaded.delete(file));
      loaded.set(file, loading);
    }
    return loaded.get(file)!;
  };
}
