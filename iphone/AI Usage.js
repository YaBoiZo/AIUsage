// Variables used by Scriptable.
// These must be at the very top of the file. Do not edit.
// icon-color: deep-gray; icon-glyph: chart-bar;

// ---------------------------------------------------------------------------
// AI Usage - iPhone widget
//
// Reads aiusage-state.json, which the Mac collector mirrors into Scriptable's
// iCloud folder. The file stores percent USED (what every provider's API
// reports); bars and numbers here show what is LEFT, so a full bar is healthy.
//
// Widget sizes:
//   small  - the single most-constrained provider
//   medium - one bar per provider
//   large  - every provider broken down by limit window (5-hour / weekly)
// ---------------------------------------------------------------------------

const STATE_FILE = "aiusage-state.json"

const THEME = {
  bg:         new Color("#17181B"),
  card:       new Color("#1F2126"),
  track:      new Color("#FFFFFF", 0.09),
  textHigh:   new Color("#ECEDEF"),
  textMid:    new Color("#9AA0A8"),
  textLow:    new Color("#6B717A"),
  warn:       new Color("#E8A33D"),
  danger:     new Color("#E5534B"),
  fallback:   new Color("#7C8CF8"),
}

// --- data ------------------------------------------------------------------

function loadState() {
  const fm = FileManager.iCloud()
  const path = fm.joinPath(fm.documentsDirectory(), STATE_FILE)
  if (!fm.fileExists(path)) return null
  try {
    // The file may only exist as a placeholder until iCloud pulls it down.
    if (!fm.isFileDownloaded(path)) fm.downloadFileFromiCloud(path)
    return JSON.parse(fm.readString(path))
  } catch (e) {
    return null
  }
}

function activeProviders(state) {
  return (state.providers || []).filter(p => p.windows && p.windows.length > 0)
}

function accentColor(accentHex) {
  try { return new Color(accentHex) } catch (e) { return THEME.fallback }
}

function remainingOf(usedPercent) {
  return Math.max(0, Math.min(100, 100 - (usedPercent || 0)))
}

function pct(value) { return `${Math.round(value)}%` }
function left(value) { return `${Math.round(value)}% left` }

function resetLabel(window) {
  if (!window.resets_at) return ""
  const remaining = window.resets_at * 1000 - Date.now()
  if (remaining <= 0) return "rolled over"
  const minutes = Math.floor(remaining / 60000)
  if (minutes < 60) return `resets in ${minutes}m`
  const hours = Math.floor(minutes / 60)
  if (hours < 24) {
    const rem = minutes % 60
    return rem ? `resets in ${hours}h ${rem}m` : `resets in ${hours}h`
  }
  const days = Math.floor(hours / 24)
  const rem = hours % 24
  return rem ? `resets in ${days}d ${rem}h` : `resets in ${days}d`
}

function ageLabel(epochSeconds) {
  if (!epochSeconds) return "no data yet"
  const seconds = Math.floor(Date.now() / 1000 - epochSeconds)
  if (seconds < 90) return "just now"
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return `${minutes}m ago`
  const hours = Math.floor(minutes / 60)
  if (hours < 24) return `${hours}h ago`
  return `${Math.floor(hours / 24)}d ago`
}

// --- drawing ---------------------------------------------------------------

// Bars are drawn to an image rather than composed from stacks: Scriptable
// stacks cannot express a fractional width against an unknown container size.
// Filled by REMAINING: full means plenty left, empty means nearly out.
function barImage(remaining, color, width, height) {
  const ctx = new DrawContext()
  ctx.size = new Size(width, height)
  ctx.opaque = false
  ctx.respectScreenScale = true

  const radius = height / 2
  ctx.setFillColor(THEME.track)
  ctx.fillRoundedRect(new Rect(0, 0, width, height), radius, radius)

  const fraction = Math.max(0, Math.min(1, remaining / 100))
  if (fraction > 0) {
    // Keep a visible sliver so a small non-zero value never reads as empty.
    const filled = Math.max(height, width * fraction)
    ctx.setFillColor(color)
    ctx.fillRoundedRect(new Rect(0, 0, filled, height), radius, radius)
  }
  return ctx.getImage()
}

function addBar(stack, remaining, accentHex, width, height, dimmed) {
  const color = accentColor(accentHex)
  const img = stack.addImage(barImage(remaining, color, width, height))
  img.imageSize = new Size(width, height)
  if (dimmed) img.imageOpacity = 0.45
}

function addText(stack, value, size, color, bold) {
  const t = stack.addText(value)
  t.font = bold ? Font.semiboldSystemFont(size) : Font.systemFont(size)
  t.textColor = color
  t.lineLimit = 1
  return t
}

// --- widget layouts --------------------------------------------------------

function header(widget, state) {
  const row = widget.addStack()
  row.centerAlignContent()
  addText(row, "AI Usage", 12, THEME.textHigh, true)
  row.addSpacer()
  addText(row, ageLabel(state.generated_at), 9, THEME.textLow, false)
}

function providerRow(container, provider, width, showWindows) {
  const card = container.addStack()
  card.layoutVertically()
  card.setPadding(9, 10, 9, 10)
  card.backgroundColor = THEME.card
  card.cornerRadius = 9

  const inner = width - 20
  const dimmed = provider.status === "stale"
  const headline = provider.headline_percent || 0

  const top = card.addStack()
  top.centerAlignContent()

  const dot = top.addStack()
  dot.size = new Size(6, 6)
  dot.cornerRadius = 3
  dot.backgroundColor = accentColor(provider.accent)
  top.addSpacer(6)

  addText(top, provider.name, 11.5, THEME.textHigh, true)
  if (dimmed) {
    top.addSpacer(5)
    addText(top, "stale", 8.5, THEME.warn, true)
  }
  top.addSpacer()
  addText(top, left(remainingOf(headline)), 11.5, THEME.textHigh, true)

  card.addSpacer(6)
  addBar(card, remainingOf(headline), provider.accent, inner, 7, dimmed)

  if (!showWindows) return

  // Widgets cannot expand, so the large size simply always shows the detail
  // that the Mac app hides behind its disclosure arrow.
  for (const w of provider.windows) {
    card.addSpacer(8)

    const line = card.addStack()
    line.centerAlignContent()
    addText(line, w.label, 9.5, THEME.textMid, false)
    line.addSpacer()
    addText(line, left(remainingOf(w.used_percent)), 9.5, THEME.textMid, true)

    card.addSpacer(4)
    addBar(card, remainingOf(w.used_percent), provider.accent, inner, 4, dimmed)

    const reset = resetLabel(w)
    if (reset) {
      card.addSpacer(3)
      addText(card, reset, 8.5, THEME.textLow, false)
    }
  }
}

function buildSmall(widget, state) {
  const providers = activeProviders(state)
  if (!providers.length) return emptyState(widget)

  // Whichever provider has the least left is the one worth the glance.
  const top = providers.reduce((a, b) =>
    (b.headline_percent || 0) > (a.headline_percent || 0) ? b : a)
  const headline = top.headline_percent || 0
  const dimmed = top.status === "stale"

  addText(widget, top.name, 12, THEME.textHigh, true)
  widget.addSpacer(2)

  const big = widget.addText(pct(remainingOf(headline)))
  big.font = Font.semiboldRoundedSystemFont(34)
  big.textColor = THEME.textHigh

  addText(widget, "left", 9.5, THEME.textLow, false)
  widget.addSpacer(8)
  addBar(widget, remainingOf(headline), top.accent, 130, 7, dimmed)
  widget.addSpacer(7)

  for (const w of top.windows) {
    const row = widget.addStack()
    row.centerAlignContent()
    addText(row, w.label.replace(" session", ""), 9, THEME.textMid, false)
    row.addSpacer()
    addText(row, pct(remainingOf(w.used_percent)), 9, THEME.textMid, true)
    widget.addSpacer(2)
  }
}

function buildMedium(widget, state) {
  const providers = activeProviders(state)
  header(widget, state)
  if (!providers.length) return emptyState(widget)
  widget.addSpacer(8)

  for (const p of providers.slice(0, 3)) {
    providerRow(widget, p, 300, false)
    widget.addSpacer(6)
  }
}

function buildLarge(widget, state) {
  const providers = activeProviders(state)
  header(widget, state)
  if (!providers.length) return emptyState(widget)
  widget.addSpacer(8)

  for (const p of providers.slice(0, 3)) {
    providerRow(widget, p, 300, true)
    widget.addSpacer(7)
  }
  widget.addSpacer()
}

function emptyState(widget) {
  widget.addSpacer()
  addText(widget, "No usage data", 12, THEME.textMid, true)
  addText(widget, "Run Claude or Codex on your Mac", 9, THEME.textLow, false)
  widget.addSpacer()
}

// --- entry point -----------------------------------------------------------

const widget = new ListWidget()
widget.backgroundColor = THEME.bg
widget.setPadding(12, 12, 12, 12)

const state = loadState()

if (!state) {
  widget.addSpacer()
  addText(widget, "Not synced", 12, THEME.textMid, true)
  addText(widget, `${STATE_FILE} not found in Scriptable's iCloud folder`, 9, THEME.textLow, false)
  widget.addSpacer()
} else {
  const size = config.widgetFamily || "medium"
  if (size === "small") buildSmall(widget, state)
  else if (size === "large" || size === "extraLarge") buildLarge(widget, state)
  else buildMedium(widget, state)
}

// Ask iOS to refresh roughly every 15 minutes.
widget.refreshAfterDate = new Date(Date.now() + 15 * 60 * 1000)

if (config.runsInWidget) {
  Script.setWidget(widget)
} else {
  await widget.presentMedium()
}
Script.complete()
