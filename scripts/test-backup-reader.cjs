#!/usr/bin/env node
// Requires Node 22+ and the synthetic attachments from BackupReaderTests.
// Include BackupRetrievalTests in the same run to also check the 82-item backup.
// xcrun xcresulttool export attachments --path tests.xcresult --output-path attachments
// Pass the BackupScaleTests attachments for the 10,000-item and 256 MiB+ cases.
// node scripts/test-backup-reader.cjs attachments [scale-attachments]
const assert = require("node:assert/strict")
const { createHash, webcrypto } = require("node:crypto")
const { readFileSync, openAsBlob } = require("node:fs")
const { join } = require("node:path")
const { runInNewContext } = require("node:vm")
const { crc32 } = require("node:zlib")

const directory = process.argv[2]
assert(directory, "Supply a directory of exported XCTest attachments")
const records = JSON.parse(readFileSync(join(directory, "manifest.json"), "utf8"))
const record = records.find(item => item.testIdentifier === "BackupReaderTests/testPortableReaderFixture()")
assert(record, "Run BackupReaderTests/testPortableReaderFixture first")
function fixturePath(name, source = record, folder = directory) {
    const item = source.attachments.find(file => file.suggestedHumanReadableName.startsWith(name + "_"))
    assert(item && /^[A-F0-9-]+(?:\.\w+)?$/i.test(item.exportedFileName), "Missing fixture " + name)
    return join(folder, item.exportedFileName)
}
const fixture = (...args) => readFileSync(fixturePath(...args))

const project = join(__dirname, "..")
const html = readFileSync(join(project, "ZeroNet-Space/Resources/SealedPocket-Reader.html"), "utf8")
const policy = html.match(/http-equiv="Content-Security-Policy" content="([^"]+)"/)[1]
for (const type of ["script", "style"]) {
    const bodies = Array.from(html.matchAll(new RegExp("<" + type + "(?: [^>]*)?>([\\s\\S]*?)</" + type + ">", "g")))
    const hashes = bodies.map(match => "'sha256-" + createHash("sha256").update(match[1]).digest("base64") + "'")
    assert.equal(hashes.length, type === "script" ? 3 : 1)
    assert.equal(policy.match(new RegExp(type + "-src ([^;]+)"))[1], hashes.join(" "))
}
assert.match(policy, /connect-src 'none'/)
assert.doesNotMatch(html, /unsafe-inline|unsafe-eval|\.innerHTML|document\.write|<iframe|<script[^>]+src=/i)

// Run the trusted, checked-in code that ships in the HTML. No fixture or
// user-provided content is executed. Standard Web Crypto performs all reads.
const sources = Array.from(html.matchAll(/<script id="(?:archive|export)-code">([\s\S]*?)<\/script>/g))
assert.equal(sources.length, 2)
const { archive, output } = runInNewContext(
    sources.map(part => part[1]).join("\n;\n") + "\n;({archive: PocketArchive, output: PocketExport})",
    { crypto: webcrypto, TextEncoder, TextDecoder, Blob, atob, DOMException },
    { filename: "SealedPocket-Reader.html", contextCodeGeneration: { strings: false, wasm: false } }
)

// Independent verification of each local ZIP header and stored original.
function unpack(data) {
    const files = new Map()
    let offset = 0
    while (data.readUInt32LE(offset) === 0x04034b50) {
        assert.equal(data.readUInt16LE(offset + 6), 0x800)
        assert.equal(data.readUInt16LE(offset + 8), 0)
        const size = data.readUInt32LE(offset + 18)
        const length = data.readUInt16LE(offset + 26)
        const file = data.toString("utf8", offset + 30, offset + 30 + length)
        assert(!files.has(file) && !/[\/\\]/.test(file))
        const start = offset + 30 + length + data.readUInt16LE(offset + 28)
        const original = data.subarray(start, start + size)
        assert.equal(crc32(original), data.readUInt32LE(offset + 14))
        files.set(file, original)
        offset = start + size
    }
    assert.equal(data.readUInt32LE(offset), 0x02014b50)
    assert.equal(data.readUInt32LE(data.length - 22), 0x06054b50)
    assert.equal(data.readUInt16LE(data.length - 12), files.size)
    assert.equal(data.readUInt32LE(data.length - 6), offset)
    return files
}

function destination(fail = false) {
    const missing = () => { throw new DOMException("Missing", "NotFoundError") }
    const saved = new Map()
    const root = {
        getFileHandle(name, options) {
            if (!options?.create) return missing()
            assert(!saved.has(name))
            const buffers = []
            return {
                createWritable: () => ({
                    write(bytes) {
                        if (fail) throw new Error("Full")
                        buffers.push(Buffer.from(bytes))
                    },
                    close() { saved.set(name, Buffer.concat(buffers)) },
                    abort() { root.cancelled = true }
                })
            }
        }
    }
    return { root, saved, getDirectoryHandle: (_, options) => options?.create ? root : missing() }
}

// The browser passes a directory handle. Use a bounded sink instead of keeping
// another full copy in memory. Verify every byte, including the short last frame.
async function checkStream(file, password) {
    const block = 1024 * 1024
    const bytes = 256 * block + 509
    const original = createHash("sha256")
    for (let i = 0; i < 256; i++) original.update(Buffer.alloc(block, i))
    original.update(Buffer.alloc(509, 0xa9))
    const { signal } = new AbortController()
    const vault = await archive.open(file, password, signal)
    try {
        const items = vault.entries
        assert.equal(items.length, 1)
        assert.equal(items[0].size, bytes)
        assert(output.large(items))
        await assert.rejects(output.downloadable(vault, items, signal, () => {}), { name: "RangeError" })
        for (const interrupt of [true, false]) {
            const action = new AbortController()
            const actual = createHash("sha256")
            let count = 0, aborted = false, closed = false, saved = 0
            const directory = destination()
            directory.root.getFileHandle = (name, options) => {
                assert.equal(name, "BeyondZIP.bin")
                if (!options?.create) throw new DOMException("Missing", "NotFoundError")
                return { createWritable: async () => ({
                    async write(data) {
                        assert(data.length > 0 && data.length <= block)
                        count += data.length
                        actual.update(data)
                        if (interrupt) action.abort()
                    },
                    async abort() { aborted = true },
                    async close() { closed = true }
                }) }
            }
            const result = output.folder(vault, items, directory, action.signal, n => { saved = n })
            if (interrupt) {
                await assert.rejects(result, { name: "AbortError" })
                assert(count > 0 && count <= block)
                assert(aborted && !closed && saved === 0)
            } else {
                await result
                assert(closed && !aborted && saved === 1)
                assert.equal(count, bytes)
                assert.equal(actual.digest("hex"), original.digest("hex"))
            }
        }
    } finally {
        vault.close()
    }
}

async function check() {
    const password = "SyntheticReader-海岸-2042"
    const { signal } = new AbortController()
    const bytes = fixture("ReaderFixture")
    const file = new Blob([bytes])
    const image = fixture("ReaderAmber")
    const movie = readFileSync(join(project, "ZeroNet-SpaceTests/Fixtures/folder-sample.mp4"))
    const changed = Buffer.from(bytes)
    changed[changed.length - 1] ^= 1
    for (const [input, key] of [[file, "Wrong fixture password"], [file.slice(0, -1), password],
        [new Blob([file, Uint8Array.of(7)]), password], [new Blob([changed]), password]]) {
        await assert.rejects(archive.open(input, key, signal))
    }
    const abort = new AbortController()
    await assert.rejects(archive.open(file, password, abort.signal, () => abort.abort()), { name: "AbortError" })
    const vault = await archive.open(file, password, signal)
    const items = vault.entries
    assert.equal(vault.folderCount, 2)
    assert.equal(items.length, 5)
    const live = items.find(item => item.live)
    assert.equal(live.folder, "Coast / Sunday")
    const pair = await vault.extract(live)
    assert.deepEqual(Buffer.from(pair[0].bytes), image)
    assert.deepEqual(Buffer.from(pair[1].bytes), movie)
    await assert.rejects(vault.extract({ ...live }))
    await assert.rejects(vault.extract(live, abort.signal), { name: "AbortError" })
    const download = await output.downloadable(vault, items, signal, () => {})
    const files = unpack(Buffer.from(await download.blob.arrayBuffer()))
    assert.equal(files.size, 7)
    assert.deepEqual(files.get("Route.bin"), Buffer.alloc(1024 * 1024 + 57, 0x4c))
    assert.deepEqual(files.get("Amber.png"), image)
    assert.deepEqual(files.get("Amber (2).png"), image)
    assert.deepEqual(files.get("Sea _postcard_-01.png"), image)
    assert.equal(files.get("Sea _postcard_.txt").toString(), "Sea <postcard>\n\nKeep the original.")
    assert.deepEqual(files.get(files.has("Amber.mov") ? "Amber.mov" : "Amber (2).mov"), movie)
    assert(files.has("_b_Label_b_.html.bin"))
    const folder = destination()
    let written = 0
    await output.folder(vault, items, folder, signal, count => { written = count })
    assert.deepEqual(folder.saved, files)
    assert.equal(written, 7)
    const full = destination(true)
    await assert.rejects(output.folder(vault, items, full, signal, () => assert.fail()), /Full/)
    assert(full.root.cancelled && full.saved.size === 0)
    await assert.rejects(output.folder(vault, items, { getDirectoryHandle: () => ({}) }, signal, () => assert.fail()), /Occupied/)
    assert(output.large([{ size: 256 * 1024 * 1024 + 1 }]))
    assert(output.large(Array(2001).fill({ size: 1 })))
    vault.close()
    await assert.rejects(vault.extract(live))
    console.log("PASS  Reader CSP, Swift interoperability, rejection, lock, ZIP and folder exports (7 originals)")

    const testArchivePassword = "SyntheticTrip2042"
    const overLimit = records.find(item => item.testIdentifier.startsWith("BackupRetrievalTests/testFreeOwnerCanReadAndExportAll82Originals"))
    if (overLimit) {
        const backup = new Blob([fixture("OverLimitFixture", overLimit)])
        const large = await archive.open(backup, testArchivePassword, signal)
        assert.equal(large.entries.length, 82)
        const all = await output.downloadable(large, large.entries, signal, () => {})
        const contents = unpack(Buffer.from(await all.blob.arrayBuffer()))
        assert.equal(contents.size, 82)
        for (let index = 1; index <= 82; index++) {
            const name = "Coast-" + String(index).padStart(3, "0")
            assert.deepEqual(contents.get(name + ".txt"), Buffer.from("SealedPocket · 海岸 · " + name + "\n"))
        }
        large.close()
        console.log("PASS  Read and export 82 originals from the same Swift backup without an import quota")
    } else {
        console.log("SKIP  Add BackupRetrievalTests for the 82-item fixture")
    }
    const scaleDirectory = process.argv[3] ?? directory
    const scaleRecords = JSON.parse(readFileSync(join(scaleDirectory, "manifest.json"), "utf8"))
    const scale = scaleRecords.find(item => item.testIdentifier.startsWith("BackupScaleTests/testVerifySearchAndExtract"))
    if (scale) {
        const blob = new Blob([fixture("ScaleFixture", scale, scaleDirectory)])
        const slice = blob.slice.bind(blob)
        let reads = 0
        blob.slice = (...args) => { reads++; return slice(...args) }
        const big = await archive.open(blob, testArchivePassword, signal)
        assert.equal(big.entries.length, 10_000)
        assert(output.large(big.entries))
        const initialReads = reads
        const [end] = await big.extract(big.entries.at(-1))
        assert.equal(end.name, "Coast-10000.txt")
        assert.deepEqual(Buffer.from(end.bytes), Buffer.from("Last train · 海岸 · 10000\n"))
        assert(reads > initialReads, "Saving must reread the selected record")
        const [first] = await big.extract(big.entries[0])
        assert.deepEqual(Buffer.from(first.bytes), Buffer.from("Train ticket\n"))
        big.close()
        assert(initialReads < 20, "Small records needed " + initialReads + " file slices")
        console.log("PASS  Verified 10,000 items in " + initialReads + " file slices and reread both ends")
    } else if (process.argv[3]) {
        assert.fail("Missing the requested 10,000-item Swift fixture")
    }
    const stream = scaleRecords.find(item => item.testIdentifier === "BackupScaleTests/testStreamOriginalLargerThanZIPLimit()")
    if (stream) {
        await checkStream(await openAsBlob(fixturePath("StreamFixture", stream, scaleDirectory)), testArchivePassword)
        console.log("PASS  Rejected ZIP, cancelled a stream and retried all 268,435,965 bytes from Swift")
    } else {
        console.log("SKIP  Include BackupScaleTests/testStreamOriginalLargerThanZIPLimit for the large single file")
    }
}
check().catch(error => { console.error(error.message); process.exitCode = 1 })
