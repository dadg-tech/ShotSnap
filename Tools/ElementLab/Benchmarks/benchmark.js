// Run the actual detector without loading a browser. Preview creation, file I/O,
// validation and the first call on each input are outside the timed interval.
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const assert = require('node:assert/strict')
const source = fs.readFileSync(path.join(__dirname, '../Shortcut/crop.js'), 'utf8')
const card = vm.runInThisContext('(function () {\n' + source + '\nreturn card;\n})()')
const [manifest, temp, iterations] = process.argv.slice(2)
const results = {}
for (const {id, width, height, previewBytes} of JSON.parse(fs.readFileSync(manifest))) {
    results[id] = {}
    for (const key of Object.keys(previewBytes)) {
        const columns = Number(key)
        const rgba = fs.readFileSync(path.join(temp, id + '-' + columns + '.rgba'))
        assert.equal(rgba.length, columns * height * 4)
        for (const mode of (columns === 96 ? [key, 'plus', 'plus-v2'] : [key])) {
            const run = () => card(rgba, width, height, columns, mode !== key, mode === 'plus-v2')
            const first = run()
            const times = []
            for (let i = 0; i < Number(iterations); i++) {
                const t = process.hrtime.bigint()
                const result = run()
                times.push(Number(process.hrtime.bigint() - t) / 1e6)
                assert.deepEqual(result, first, 'unstable result for ' + id)
            }
            results[id][mode] = {
                bounds: first ? [first.start, first.end] : null, times
            }
        }
    }
}
process.stdout.write(JSON.stringify(results))
