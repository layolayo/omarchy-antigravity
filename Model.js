.pragma library

function clamp01(v) {
  var n = Number(v)
  if (isNaN(n)) return 0
  return Math.max(0, Math.min(1, n))
}

function slugify(text) {
  return String(text || "limit")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "") || "limit"
}

function classifyLimitId(title, label, idx) {
  var hay = (String(title || "") + " " + String(label || "")).toLowerCase()
  if (hay.indexOf("session") !== -1 || hay.indexOf("5-hour") !== -1 || hay.indexOf("5h") !== -1) {
    return "session"
  }
  if (hay.indexOf("weekly") !== -1 || hay.indexOf("7-day") !== -1) {
    return "weekly"
  }
  return slugify(title || label || ("limit-" + idx))
}

function formatModelName(rawKey) {
  if (!rawKey) return ""
  var s = String(rawKey).trim()
  if (!s || s === "unknown" || s.length > 64) return ""

  var effort = ""
  var m = s.match(/-(low|medium|high)$/i)
  if (m) {
    effort = m[1].charAt(0).toUpperCase() + m[1].slice(1).toLowerCase()
    s = s.slice(0, -m[0].length)
  }

  var words = s.split(/[-_]+/)
  var titled = []
  for (var i = 0; i < words.length; i++) {
    var w = words[i]
    if (!w) continue
    if (/^(gpt|oss|pro)$/i.test(w)) titled.push(w.toUpperCase())
    else titled.push(w.charAt(0).toUpperCase() + w.slice(1))
  }
  var label = titled.join(" ")
  return effort ? (label + " · " + effort) : label
}

var MAX_RAW_CHARS = 65536
var MAX_LIMITS = 16
var MAX_MODELS = 64

function pickTopModel(tokensByModel) {
  if (!tokensByModel || typeof tokensByModel !== "object") return ""
  var bestKey = ""
  var bestVal = -1
  var seen = 0
  for (var k in tokensByModel) {
    if (seen >= MAX_MODELS) break
    seen++
    var v = Number(tokensByModel[k]) || 0
    if (k !== "unknown" && k.length <= 64 && v > bestVal) {
      bestVal = v
      bestKey = k
    }
  }
  return formatModelName(bestKey)
}

function parseAgyRecord(rawText) {
  if (!rawText) return null
  var str = String(rawText)
  if (str.length > MAX_RAW_CHARS) return null
  var parsed
  try {
    parsed = JSON.parse(str)
  } catch (e) {
    return null
  }
  if (!parsed || typeof parsed !== "object") return null
  if (parsed.status && parsed.status !== "ok") return null

  var rawLimits = Array.isArray(parsed.limits) ? parsed.limits : []
  var limitCount = Math.min(rawLimits.length, MAX_LIMITS)
  var limits = []
  for (var i = 0; i < limitCount; i++) {
    var item = rawLimits[i]
    if (!item || typeof item !== "object") continue
    var usedFrac = clamp01(item.percent)
    var remFrac = clamp01(1.0 - usedFrac)
    var remPct = Math.round(remFrac * 100)
    var title = String(item.title || item.label || "Limit").slice(0, 48)
    var label = String(item.label || title).slice(0, 64)
    limits.push({
      id: classifyLimitId(title, label, i),
      title: title,
      label: label,
      usedFraction: usedFrac,
      remainingFraction: remFrac,
      remainingPct: remPct,
      resetsAt: item.resetsAt ? String(item.resetsAt).slice(0, 64) : ""
    })
  }

  var topModel = pickTopModel(parsed.todayTokensByModel)

  return {
    ready: !!parsed.ready,
    accountName: String(parsed.accountName || "").slice(0, 96),
    tierLabel: String(parsed.tierLabel || "").slice(0, 48),
    limitsStale: !!parsed.limitsStale,
    limitsFetchedAt: Number(parsed.limitsFetchedAt) || 0,
    usageStatusText: String(parsed.usageStatusText || "").slice(0, 160),
    authHelpText: String(parsed.authHelpText || "").slice(0, 160),
    limits: limits,
    today: {
      prompts: Math.max(0, Math.round(Number(parsed.todayPrompts) || 0)),
      sessions: Math.max(0, Math.round(Number(parsed.todaySessions) || 0)),
      totalTokens: Math.max(0, Math.round(Number(parsed.todayTotalTokens) || 0)),
      topModel: topModel
    }
  }
}

function formatCompactTokens(value) {
  var n = Math.max(0, Number(value) || 0)
  if (n >= 1000000000) return (n / 1000000000).toFixed(1) + "B"
  if (n >= 1000000) return (n / 1000000).toFixed(1) + "M"
  if (n >= 1000) return (n / 1000).toFixed(1) + "K"
  return String(Math.round(n))
}

function formatCountdown(isoStr, nowMs) {
  if (!isoStr) return ""
  var target = Date.parse(isoStr)
  if (isNaN(target)) return ""
  var diffSec = Math.floor((target - (nowMs || Date.now())) / 1000)
  if (diffSec <= 0) return "Resetting"
  if (diffSec < 60) return "< 1m"
  var days = Math.floor(diffSec / 86400)
  var hours = Math.floor((diffSec % 86400) / 3600)
  var mins = Math.floor((diffSec % 3600) / 60)
  if (days > 0) return days + "d " + hours + "h"
  if (hours > 0) return hours + "h " + mins + "m"
  return mins + "m"
}

function formatExactReset(isoStr) {
  if (!isoStr) return ""
  var d = new Date(isoStr)
  if (isNaN(d.getTime())) return ""
  var months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
  var hh = String(d.getHours()).padStart(2, "0")
  var mm = String(d.getMinutes()).padStart(2, "0")
  return d.getDate() + " " + months[d.getMonth()] + ", " + hh + ":" + mm
}

function formatResetDisplay(isoStr, showExact, nowMs) {
  if (!isoStr) return ""
  return showExact ? formatExactReset(isoStr) : formatCountdown(isoStr, nowMs)
}

function pickBarLimit(record, metric) {
  if (!record || !record.limits || record.limits.length === 0) return null
  var m = String(metric || "lowest").toLowerCase()
  if (m !== "lowest") {
    for (var i = 0; i < record.limits.length; i++) {
      if (record.limits[i].id === m) return record.limits[i]
    }
  }
  var lowest = record.limits[0]
  for (var j = 1; j < record.limits.length; j++) {
    if (record.limits[j].remainingPct < lowest.remainingPct) {
      lowest = record.limits[j]
    }
  }
  return lowest
}

function formatBarText(record, showPct, icon, metric) {
  var glyph = icon || "λ"
  if (!showPct) return glyph
  var picked = pickBarLimit(record, metric)
  if (!picked) return glyph + " --"
  return glyph + " " + picked.remainingPct + "%"
}

function findAlerts(record, thresholdPct) {
  var alerts = []
  if (!record || !record.limits) return alerts
  var thresh = Number(thresholdPct) || 20
  for (var i = 0; i < record.limits.length; i++) {
    var lim = record.limits[i]
    if (lim.remainingPct <= thresh) {
      alerts.push({
        id: lim.id,
        title: lim.title,
        pct: lim.remainingPct
      })
    }
  }
  return alerts
}

function getStatusColor(remainingPct, fg, urgent, warning, thresholdPct) {
  var thresh = Number(thresholdPct) || 20
  if (remainingPct <= thresh) return urgent
  if (remainingPct <= thresh + 15) return warning
  return fg
}
