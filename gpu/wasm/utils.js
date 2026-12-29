(function() {
/**
 * Writes the loaded file descriptor `{ptr, len}` into wasm memory at
 * `resultPtr` for the wasm caller.
 */
function writeLoadedFile(mem, resultPtr, ptr, len) {
    const intSize = mem.intSize;
    const view = new DataView(mem.mem.buffer, resultPtr, 2 * intSize);
    view.setUint32(0, ptr, true);
    view.setUint32(intSize, len, true);
}

/**
 * Allocates `bytes` inside wasm memory through `js_alloc` and publishes the
 * allocation to the wasm caller at `resultPtr`.
 *
 * The allocation can grow memory, which detaches the old ArrayBuffer, so the
 * view over wasm memory is created after `js_alloc` returns.
 */
function storeLoadedBytes(mem, bytes, path, resultPtr) {
    let ptr = 0;
    if (bytes.length > 0) {
        ptr = mem.exports.js_alloc(bytes.length);
        if (!ptr) {
            console.error(`Could not allocate ${bytes.length} bytes for ${path}`);
            return -1;
        }
        new Uint8Array(mem.mem.buffer, ptr, bytes.length).set(bytes);
    }
    writeLoadedFile(mem, resultPtr, ptr, bytes.length);
    return 0;
}

class UtilsInterface {
    /**
     * @param {WasmMemoryInterface} mem
     */
    constructor(mem) {
        this.mem = mem;
    }

    /**
     * Loads `path` over HTTP without a fixed-size wasm staging buffer.
     *
     * Suspending: the fetch runs on the event loop while the wasm stack is
     * parked, so large files such as Sponza.glb do not block the page or hit a
     * compile-time buffer limit. The returned bytes are allocated with the
     * wasm module's `js_alloc` export and owned by the Odin caller, which
     * copies them into its allocator and releases the wasm block with
     * `js_free`.
     */
    async loadFileAsync(pathPtr, pathLen, resultPtr) {
        const path = this.mem.loadString(pathPtr, pathLen);
        try {
            const response = await fetch(path);
            if (!response.ok) {
                console.error(`HTTP ${response.status} loading ${path}`);
                return -1;
            }
            const bytes = new Uint8Array(await response.arrayBuffer());
            return storeLoadedBytes(this.mem, bytes, path, resultPtr);
        } catch (e) {
            console.error(`Error loading ${path}:`, e);
            return -1;
        }
    }

    /**
     * Synchronous fallback for browsers without JSPI / WebAssembly.Suspending
     * (used by the WebGL2 build on those browsers). It uses the same
     * `js_alloc` result-channel as the async path, without the fixed 8 MiB
     * wasm staging buffer.
     */
    loadFileSync(pathPtr, pathLen, resultPtr) {
        const path = this.mem.loadString(pathPtr, pathLen);
        try {
            const xhr = new XMLHttpRequest();
            xhr.open('GET', path, false); // false = synchronous
            xhr.overrideMimeType('text/plain; charset=x-user-defined');
            xhr.send();
            if (xhr.status === 200) {
                const responseText = xhr.responseText;
                const bytes = new Uint8Array(responseText.length);
                for (let i = 0; i < responseText.length; i++) {
                    bytes[i] = responseText.charCodeAt(i) & 0xff;
                }
                return storeLoadedBytes(this.mem, bytes, path, resultPtr);
            }
            console.error(`HTTP ${xhr.status} loading ${path}`);
            return -1;
        } catch (e) {
            console.error(`Error loading ${path}:`, e);
            return -1;
        }
    }

    /**
     * Triggers a browser download containing `dataLen` bytes from wasm memory at
     * `dataPtr`, named by the string at `pathPtr`/`pathLen`.
     *
     * The bytes are copied into a Blob before the Odin side releases its buffer,
     * so the download owns a stable snapshot of the screenshot.
     */
    saveFile(pathPtr, pathLen, dataPtr, dataLen) {
        const filename = this.mem.loadString(pathPtr, pathLen);
        try {
            const bytes = this.mem.mem.buffer.slice(dataPtr, dataPtr + dataLen);
            const blob = new Blob([bytes], { type: 'application/octet-stream' });
            const url = URL.createObjectURL(blob);
            const link = document.createElement('a');
            link.href = url;
            link.download = filename;
            document.body.appendChild(link);
            link.click();
            link.remove();
            setTimeout(() => URL.revokeObjectURL(url), 1000);
            return 0;
        } catch (e) {
            console.error(`Error saving ${filename}:`, e);
            return -1;
        }
    }

    getInterface() {
        const canSuspend = typeof WebAssembly.Suspending === 'function' &&
            typeof WebAssembly.promising === 'function';
        return {
            /**
             * Loads `path` over HTTP and hands the bytes to the wasm side.
             *
             * `resultPtr` points at `{ptr: uintptr, len: uintptr}`; the caller
             * owns that allocation and frees it with the wasm allocator.
             *
             * @param {number} pathPtr
             * @param {number} pathLen
             * @param {number} resultPtr
             * @return {number|Promise<number>} 0 on success, -1 on failure
             */
            js_load_file: canSuspend
                ? new WebAssembly.Suspending(this.loadFileAsync.bind(this))
                : this.loadFileSync.bind(this),
            /**
             * Saves wasm memory bytes as a browser download.
             *
             * @param {number} pathPtr
             * @param {number} pathLen
             * @param {number} dataPtr
             * @param {number} dataLen
             * @return {number} 0 on success, -1 on failure
             */
            js_save_file: this.saveFile.bind(this),
        };
    } // getInterface
}

window.odin = window.odin || {};
window.odin.UtilsInterface = UtilsInterface;
})();
