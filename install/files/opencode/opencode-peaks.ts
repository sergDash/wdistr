#!/usr/bin/env bun
// Держит окна пикового тарифа в согласии с каталогом Go.
//
// Окна живут только в GET https://opencode.ai/inference/go/openai/v1/models: models.dev
// отдаёт Go-модели без множителей, а эндпоинт лимитов — только метры. Поэтому таблица
// лежит в патче, а этот скрипт её либо сверяет (таймер), либо перезаписывает (сборка).
//
//   opencode-peaks.ts <каталог>            сверить и выйти с кодом 1 при расхождении
//   opencode-peaks.ts --write <каталог>    заменить блок между маркерами свежими значениями
//
// Если каталог недоступен или ключа нет, скрипт ничего не меняет и выходит с кодом 0:
// офлайн-сборка должна остаться возможной, а таймер — не будить зря.
//
// Ключ берётся из таблицы credential в ~/.local/share/opencode/opencode.db: сначала
// opencode-go, иначе ключ или OAuth-токен интеграции opencode. Ту же сверку ежедневно
// запускает пользовательский opencode-watch.timer
// (~/.config/systemd/user/opencode-watch.{timer,service} → ~/bin/opencode-watch.ts).

import { Database } from "bun:sqlite"
import { readFile, writeFile } from "node:fs/promises"
import { homedir } from "node:os"
import { join } from "node:path"

const args = process.argv.slice(2)
const write = args.includes("--write")
const root = args.find((arg) => !arg.startsWith("--"))
if (!root) {
  console.error("Укажи каталог сборки: opencode-peaks.ts [--write] ~/src/opencode")
  process.exit(0)
}

const file = join(root, "packages/tui/src/feature-plugins/sidebar/tariff.ts")
const database = join(homedir(), ".local/share/opencode/opencode.db")
const url = "https://opencode.ai/inference/go/openai/v1/models"

const warn = (message: string) => console.error(`Окна тарифа: ${message} — оставляю как есть`)

// "01:30" в минуты от полуночи UTC.
const minutes = (value: string) => {
  const [hours, mins] = value.split(":")
  return Number(hours) * 60 + Number(mins)
}

const dayNumber: Record<string, number> = { sun: 0, mon: 1, tue: 2, wed: 3, thu: 4, fri: 5, sat: 6 }

type Rate = { factor: number; days: number[]; windows: number[][] }

// Окна из множителей каталога в том же виде, в каком они лежат в tariff.ts.
const rateOf = (cost: any): Rate | undefined => {
  const [rate] = (cost?.multipliers ?? []).flatMap((multiplier: any) => {
    const when = multiplier?.when
    if (typeof multiplier?.factor !== "number") return []
    if (!when?.utc_days?.in || !Array.isArray(when.any)) return []
    const windows = when.any.flatMap((group: any) => {
      const start = group?.all?.find((item: any) => item?.utc_hours?.gte)?.utc_hours.gte
      const end = group?.all?.find((item: any) => item?.utc_hours?.lt)?.utc_hours.lt
      return start === undefined || end === undefined ? [] : [[minutes(start), minutes(end)]]
    })
    if (windows.length === 0) return []
    return [{ factor: multiplier.factor, days: [...new Set(when.utc_days.in.map((day: string) => dayNumber[day]))], windows }]
  })
  return rate
}

const text = await readFile(file, "utf8")
// Совпадает ли номер модели в таблице с тем, что нашла проверка: ключи пишутся как provider/model.
const keyed = (id: string) => `opencode-go/${id}`

let key = ""
try {
  const db = new Database(database, { readonly: true })
  // Отдельного ключа opencode-go может не быть: Go работает и с ключом интеграции opencode.
  const row = db
    .query(
      "SELECT value FROM credential WHERE integration_id IN ('opencode-go', 'opencode') ORDER BY CASE integration_id WHEN 'opencode-go' THEN 0 ELSE 1 END LIMIT 1",
    )
    .get() as { value?: string } | null
  db.close()
  const credential = row?.value ? JSON.parse(row.value) : undefined
  key = credential?.type === "oauth" ? (credential.access ?? "") : (credential?.key ?? "")
} catch {
  key = ""
}
if (!key) {
  warn("в opencode.db нет ключа opencode-go или opencode")
  process.exit(0)
}

let remote: any
try {
  const response = await fetch(url, {
    headers: { Authorization: `Bearer ${key}`, Accept: "application/json", "User-Agent": "opencode/2.5.1" },
  })
  if (!response.ok) {
    warn(`каталог ответил ${response.status}`)
    process.exit(0)
  }
  remote = await response.json()
} catch (error) {
  warn(`каталог недоступен (${error})`)
  process.exit(0)
}

// Все модели, у которых каталог объявляет окна: эндпоинт перечисляет только Go-модели, а
// список моделей с множителями не ведётся здесь вручную.
const fresh = new Map<string, Rate>()
for (const model of remote?.data ?? []) {
  const rate = rateOf(model.cost)
  if (rate) fresh.set(keyed(model.id), rate)
}
if (fresh.size === 0) {
  warn("в каталоге нет моделей Go с окнами")
  process.exit(0)
}

const literal = [...fresh.entries()]
  .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
  .map(
    ([name, rate]) =>
      `  ${JSON.stringify(name)}: { factor: ${rate.factor}, days: [${rate.days.join(", ")}], windows: [${rate.windows
        .map(([start, end]) => `[${start}, ${end}]`)
        .join(", ")}] },`,
  )
  .join("\n")

if (write) {
  const begin = "  // tariff:begin"
  const end = "  // tariff:end"
  const from = text.indexOf(begin)
  const to = text.indexOf(end)
  if (from === -1 || to === -1 || to < from) {
    console.error("Окна тарифа: не нашёл маркеры tariff:begin/tariff:end в tariff.ts")
    process.exit(1)
  }
  const next = text.slice(0, from + begin.length) + "\n" + literal + "\n" + text.slice(to)
  if (next === text) {
    console.log("Окна тарифа совпадают с каталогом.")
    process.exit(0)
  }
  await writeFile(file, next)
  console.log(`Окна тарифа обновлены из каталога: ${fresh.size} ${fresh.size === 1 ? "запись" : "записи"}.`)
  for (const [name, rate] of fresh) console.log(`  ${name}: factor ${rate.factor}, дни ${rate.days.join(",")}, окна ${JSON.stringify(rate.windows)}`)
  process.exit(0)
}

// Режим сверки для таймера: сравнивает то, что уже лежит в файле, с каталогом.
const present = new Map<string, Rate>()
for (const line of text.split("\n")) {
  const match = line.match(/^\s*"([^"]+)":\s*\{ factor: (\d+), days: \[([^\]]*)\], windows: (\[.*?\]\]) \},\s*$/)
  if (!match) continue
  present.set(match[1], {
    factor: Number(match[2]),
    days: match[3].trim() === "" ? [] : match[3].split(",").map((value) => Number(value.trim())),
    windows: (JSON.parse(match[4]) as number[][]),
  })
}

const problems: string[] = []
for (const [name, rate] of fresh) {
  const local = present.get(name)
  if (!local) problems.push(`${name}: нет в патче, в каталоге ${JSON.stringify(rate)}`)
  else if (JSON.stringify(local) !== JSON.stringify(rate))
    problems.push(`${name}: в патче ${JSON.stringify(local)}, в каталоге ${JSON.stringify(rate)}`)
}
for (const name of present.keys()) if (!fresh.has(name)) problems.push(`${name}: есть в патче, в каталоге нет`)

if (problems.length > 0) {
  console.error(problems.join("\n"))
  console.error("Окна тарифа разошлись с каталогом: пересобери, сборка обновит таблицу.")
  process.exit(1)
}
console.log("Окна тарифа совпадают с каталогом.")
