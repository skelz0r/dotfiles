const [red, yellow, green, reset, raw] = process.argv.slice(2)
let parsed = JSON.parse(raw)
if (typeof parsed === "string") parsed = JSON.parse(parsed)
const order = { critical: 0, serious: 1, moderate: 2, minor: 3 }
const violations = parsed.violations.sort((a, b) => order[a.impact] - order[b.impact])
console.log(parsed.url)
if (violations.length === 0) {
  console.log(`${green}no WCAG A/AA violation found by axe${reset}`)
  process.exit(0)
}
for (const v of violations) {
  const color = order[v.impact] <= 1 ? red : yellow
  const shown = v.targets.slice(0, 3).join(", ")
  const more = v.targets.length > 3 ? ` (+${v.targets.length - 3})` : ""
  console.log(`${color}${v.impact}${reset} ${v.id} x${v.targets.length}: ${v.help}`)
  console.log(`  ${shown}${more}`)
  console.log(`  ${v.url}`)
}
process.exit(violations.some((v) => order[v.impact] <= 1) ? 1 : 0)
