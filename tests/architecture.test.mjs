import assert from 'node:assert/strict'
import { test } from 'node:test'
import { readFileSync } from 'node:fs'
import { resolve, dirname, relative, join } from 'node:path'
import ts from 'typescript'

test('frontend value imports remain acyclic and modules are reachable', () => {
  const files = new Set(ts.sys.readDirectory('src', ['.ts', '.tsx'], ['**/*.d.ts']).map(file => resolve(file)))
  const dependencies = new Map()
  for (const file of files) {
    const source = ts.createSourceFile(file, readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true)
    const edges = []
    function visit(node) {
      const declaration = ts.isImportDeclaration(node) || ts.isExportDeclaration(node)
      const dynamic = ts.isCallExpression(node) && node.expression.kind === ts.SyntaxKind.ImportKeyword
      const specifier = declaration ? node.moduleSpecifier : dynamic ? node.arguments[0] : undefined
      if (specifier && ts.isStringLiteral(specifier) && specifier.text.startsWith('.')) {
        const base = resolve(dirname(file), specifier.text)
        const target = [base, base + '.ts', base + '.tsx', join(base, 'index.ts'), join(base, 'index.tsx')].find(candidate => files.has(candidate))
        if (target) edges.push({ target, typeOnly: Boolean(node.isTypeOnly || node.importClause?.isTypeOnly) })
      }
      ts.forEachChild(node, visit)
    }
    visit(source)
    dependencies.set(file, edges)
  }
  const active = new Set(), visited = new Set()
  function check(file, stack) {
    assert.ok(!active.has(file), 'Dependencia circular: ' + [...stack, file].map(path => relative(process.cwd(), path)).join(' → '))
    if (visited.has(file)) return
    active.add(file)
    for (const { target, typeOnly } of dependencies.get(file)) if (!typeOnly) check(target, [...stack, file])
    active.delete(file)
    visited.add(file)
  }
  for (const file of files) check(file, [])

  const reachable = new Set()
  function walk(file) {
    if (reachable.has(file)) return
    reachable.add(file)
    for (const { target } of dependencies.get(file)) walk(target)
  }
  walk(resolve('src/main.tsx'))
  assert.deepEqual([...files].filter(file => !reachable.has(file)).map(file => relative(process.cwd(), file)), [])
})
