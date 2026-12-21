.pragma library

var base = "http://127.0.0.1:8770"
var clientHeader = "plasma"

function setPort(port) {
    base = "http://127.0.0.1:" + (port || 8770)
}

// QML's XMLHttpRequest has no timeout property, so the requests in flight carry a deadline and
// expire() ends the overdue ones. The supervisor timers in main.qml call it.
var pending = []
var defaultTimeout = 15000
// These routes wait for other sites before they answer.
var slowRoutes = {
    "/api/item": 180000, "/api/extract": 180000, "/api/feeds": 180000, "/api/discover": 60000,
    "/api/validate": 300000, "/api/feeds/update": 60000, "/api/feeds/bulk": 900000,
    "/api/opml": 1800000
}

// Writes that change many rows. While one runs, every registered view shows the busy dialog, so
// the user cannot act on rows that are about to change. The value names the operation.
var busyRoutes = {
    "/api/feeds": "add", "/api/feeds/bulk": "add", "/api/feeds/delete": "delete",
    "/api/feeds/delete-all": "deleteAll", "/api/feeds/update": "save", "/api/feeds/move": "save",
    "/api/mark-all": "markAll", "/api/mark-unread": "undo", "/api/opml": "import",
    "/api/clean": "clean"
}
var busyHandlers = []

function addBusyHandler(handler) {
    busyHandlers.push(handler)
}

function removeBusyHandler(handler) {
    var at = busyHandlers.indexOf(handler)
    if (at >= 0)
        busyHandlers.splice(at, 1)
}

function notifyBusy(kind, delta) {
    for (var i = 0; i < busyHandlers.length; ++i)
        busyHandlers[i](kind, delta)
}

function expire() {
    var now = Date.now()
    var overdue = pending.filter(function (entry) { return entry.deadline <= now })
    for (var i = 0; i < overdue.length; ++i)
        overdue[i].expire()
}

function request(method, path, body, callback) {
    var xhr = new XMLHttpRequest()
    var settled = false
    var busyKind = method === "POST" ? busyRoutes[path.split("?")[0]] : undefined
    var entry = {
        "deadline": Date.now() + (slowRoutes[path.split("?")[0]] || defaultTimeout),
        "expire": function () {
            finish(0, null, "timeout")
            xhr.abort()
        }
    }

    // Every exit goes through finish(): a request must report exactly once, or the caller's
    // loading flag stays true and the widget looks frozen instead of offline.
    function finish(status, data, text) {
        if (settled)
            return
        settled = true
        pending.splice(pending.indexOf(entry), 1)
        if (busyKind)
            notifyBusy(busyKind, -1)
        callback(status, data, text)
    }

    xhr.onreadystatechange = function () {
        if (xhr.readyState !== XMLHttpRequest.DONE)
            return
        var data = null
        try {
            data = JSON.parse(xhr.responseText)
        } catch (e) {
            data = null
        }
        finish(xhr.status, data, xhr.responseText)
    }
    // A loopback call that errors or hangs is a dead backend, not a slow one: both report status 0,
    // so the supervisor restarts it and the spinner stops.
    pending.push(entry)
    if (busyKind)
        notifyBusy(busyKind, 1)

    xhr.open(method, base + path, true)
    xhr.setRequestHeader("X-Knews-Client", clientHeader)
    if (body !== null && body !== undefined)
        xhr.setRequestHeader("Content-Type", "application/json")
    try {
        xhr.send(body === null || body === undefined ? null : JSON.stringify(body))
    } catch (e) {
        finish(0, null, String(e))
    }
}

function encode(value) {
    return encodeURIComponent(value === null || value === undefined ? "" : value)
}

function relativeTime(epoch) {
    if (!epoch || epoch <= 0)
        return ""
    var delta = Math.floor(Date.now() / 1000 - epoch)
    if (delta < 60)
        return "now"
    if (delta < 3600)
        return Math.floor(delta / 60) + "m"
    if (delta < 86400)
        return Math.floor(delta / 3600) + "h"
    if (delta < 604800)
        return Math.floor(delta / 86400) + "d"
    var d = new Date(epoch * 1000)
    var months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    var label = months[d.getMonth()] + " " + d.getDate()
    if (d.getFullYear() !== new Date().getFullYear())
        label += " " + d.getFullYear()
    return label
}

function longDate(epoch) {
    if (!epoch || epoch <= 0)
        return ""
    var d = new Date(epoch * 1000)
    var months = ["January", "February", "March", "April", "May", "June", "July",
                  "August", "September", "October", "November", "December"]
    var hh = d.getHours()
    var ampm = hh >= 12 ? "PM" : "AM"
    hh = hh % 12
    if (hh === 0)
        hh = 12
    var mm = d.getMinutes() < 10 ? "0" + d.getMinutes() : d.getMinutes()
    return months[d.getMonth()] + " " + d.getDate() + ", " + d.getFullYear() + " · " + hh + ":" + mm + " " + ampm
}

function readingTime(words) {
    if (!words || words <= 0)
        return ""
    return Math.max(1, Math.round(words / 220)) + " min read"
}

function escapeText(value) {
    return String(value === null || value === undefined ? "" : value)
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/>/g, "&gt;")
}

// Convert structured runs into Qt StyledText markup (bold, italic, links, code).
function runsToStyledText(runs, linkColor) {
    if (!runs || !runs.length)
        return ""
    var out = []
    for (var i = 0; i < runs.length; ++i) {
        var run = runs[i]
        if (!run || !run.text)
            continue
        var text = escapeText(run.text)
        if (!text)
            continue
        text = text.replace(/\n/g, "<br/>")
        if (run.mono)
            text = "<span style=\"font-family:monospace\">" + text + "</span>"
        if (run.b)
            text = "<b>" + text + "</b>"
        if (run.i)
            text = "<i>" + text + "</i>"
        if (run.href)
            text = "<a href=\"" + escapeText(run.href) + "\" style=\"color:" + linkColor + ";text-decoration:none\">" + text + "</a>"
        out.push(text)
    }
    return out.join("")
}

function plainText(runs) {
    if (!runs || !runs.length)
        return ""
    var parts = []
    for (var i = 0; i < runs.length; ++i)
        parts.push(runs[i].text || "")
    return parts.join("").replace(/\s+/g, " ").trim()
}
