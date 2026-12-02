import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  property var shell: null
  property var manifest: null
  property string omarchyPath: ""

  readonly property string pluginDir: (manifest && manifest.__sourceDir)
    ? manifest.__sourceDir
    : Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "").replace(/\/$/, "")
  readonly property string snapshotScript: pluginDir + "/scripts/snapshot.py"
  readonly property string restoreScript: pluginDir + "/scripts/restore.py"

  property var stages: []
  property bool busy: false
  property string statusMessage: ""
  property string lastError: ""

  signal stagesUpdated()
  signal snapshotFinished(bool ok, var stage, string message)
  signal restoreFinished(bool ok, var plan, string message)
  signal mutationFinished(bool ok, string action, string message)

  property string _activeOp: ""
  property string _activeTarget: ""
  property bool _refreshQueued: false
  property string _lastStdout: ""
  property string _lastStderr: ""

  function _parseJsonSafe(raw) {
    var s = String(raw || "").trim()
    if (!s) return null
    try {
      return JSON.parse(s)
    } catch (e) {
      return null
    }
  }

  function _extractError(stderrText, stdoutText, fallback) {
    var parsed = _parseJsonSafe(stderrText) || _parseJsonSafe(stdoutText)
    if (parsed && parsed.error) return String(parsed.error)
    var trimmed = String(stderrText || "").trim()
    return trimmed.length > 0 ? trimmed : fallback
  }

  function _startCommand(op, target, argv) {
    if (workerProc.running) {
      if (op === "list") {
        root._refreshQueued = true
        return false
      }
      root.lastError = "Another OmaStage operation is already running"
      return false
    }
    root._activeOp = op
    root._activeTarget = target || ""
    root._lastStdout = ""
    root._lastStderr = ""
    root.busy = true
    root.lastError = ""
    workerProc.command = argv
    workerProc.running = true
    return true
  }

  function refresh() {
    root._startCommand("list", "", ["python3", root.snapshotScript, "--list"])
  }

  function snapshotCurrent(name, tag, slug, delaySeconds) {
    var cleanName = String(name || "").trim()
    var cleanTag = String(tag || "").trim()
    var cleanSlug = String(slug || "").trim()
    var argv = ["python3", root.snapshotScript]
    if (cleanName.length > 0) argv.push("--name", cleanName)
    if (cleanTag.length > 0) argv.push("--tag", cleanTag)
    if (cleanSlug.length > 0) argv.push("--slug", cleanSlug)
    if (delaySeconds !== undefined && Number(delaySeconds) > 0) {
      argv.push("--delay", String(Number(delaySeconds)))
    }
    root.statusMessage = cleanName.length > 0
      ? ("Capturing workspace \"" + cleanName + "\"...")
      : "Capturing active workspace..."
    return root._startCommand("snapshot", cleanSlug || cleanName, argv)
  }

  function restoreStage(slug, mode) {
    var cleanSlug = String(slug || "").trim()
    if (!cleanSlug) {
      root.lastError = "Stage slug is required"
      return false
    }
    var restoreMode = (mode === "fresh") ? "fresh" : "smart"
    root.statusMessage = restoreMode === "fresh"
      ? ("Opening \"" + cleanSlug + "\" on a clean workspace...")
      : ("Restoring \"" + cleanSlug + "\"...")
    return root._startCommand(
      "restore",
      cleanSlug,
      ["python3", root.restoreScript, cleanSlug, "--mode", restoreMode]
    )
  }

  function deleteStage(slug) {
    var cleanSlug = String(slug || "").trim()
    if (!cleanSlug) {
      root.lastError = "Stage slug is required"
      return false
    }
    root.statusMessage = "Deleting stage \"" + cleanSlug + "\"..."
    return root._startCommand(
      "delete",
      cleanSlug,
      ["python3", root.snapshotScript, "--delete", cleanSlug]
    )
  }

  function renameStage(slug, newName) {
    var cleanSlug = String(slug || "").trim()
    var cleanName = String(newName || "").trim()
    if (!cleanSlug || !cleanName) {
      root.lastError = "Both slug and new name are required"
      return false
    }
    root.statusMessage = "Renaming stage to \"" + cleanName + "\"..."
    return root._startCommand(
      "rename",
      cleanSlug,
      ["python3", root.snapshotScript, "--rename", cleanSlug, cleanName]
    )
  }

  function clearMessages() {
    root.statusMessage = ""
    root.lastError = ""
  }

  Process {
    id: workerProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root._lastStdout = text
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: root._lastStderr = text
    }
    onExited: function(exitCode) {
      var op = root._activeOp
      var stdoutText = root._lastStdout
      var stderrText = root._lastStderr
      root._activeOp = ""
      root._activeTarget = ""
      root.busy = false

      if (exitCode !== 0) {
        var errMsg = root._extractError(stderrText, stdoutText, "OmaStage command failed (" + op + ")")
        root.lastError = errMsg
        root.statusMessage = ""
        if (op === "snapshot") root.snapshotFinished(false, null, errMsg)
        else if (op === "restore") root.restoreFinished(false, null, errMsg)
        else if (op === "delete" || op === "rename") root.mutationFinished(false, op, errMsg)
      } else {
        var parsed = root._parseJsonSafe(stdoutText)
        if (op === "list") {
          root.stages = Array.isArray(parsed) ? parsed : []
          root.stagesUpdated()
        } else if (op === "snapshot") {
          var label = (parsed && parsed.name) ? parsed.name : "stage"
          var winCount = (parsed && parsed.windowCount !== undefined) ? parsed.windowCount : 0
          root.statusMessage = "Saved \"" + label + "\" (" + winCount + (winCount === 1 ? " window)" : " windows)")
          root.snapshotFinished(true, parsed, root.statusMessage)
          root._refreshQueued = true
        } else if (op === "restore") {
          var launched = (parsed && parsed.launchCount !== undefined) ? parsed.launchCount : 0
          var reused = (parsed && parsed.reusedCount !== undefined) ? parsed.reusedCount : 0
          var wsId = (parsed && parsed.targetWorkspace !== undefined) ? parsed.targetWorkspace : 1
          var msg = "Switched to WS " + wsId
          if (launched > 0 && reused > 0) {
            msg += " · focused " + reused + ", launched " + launched
          } else if (launched > 0) {
            msg += " · launched " + launched + (launched === 1 ? " app" : " apps")
          } else if (reused > 0) {
            msg += " · focused " + reused + (reused === 1 ? " window" : " windows")
          }
          root.statusMessage = msg
          root.restoreFinished(true, parsed, msg)
        } else if (op === "delete") {
          root.statusMessage = "Deleted stage"
          root.mutationFinished(true, "delete", root.statusMessage)
          root._refreshQueued = true
        } else if (op === "rename") {
          var renamedTo = (parsed && parsed.name) ? parsed.name : ""
          root.statusMessage = renamedTo ? ("Renamed to \"" + renamedTo + "\"") : "Renamed stage"
          root.mutationFinished(true, "rename", root.statusMessage)
          root._refreshQueued = true
        }
      }

      if (root._refreshQueued) {
        root._refreshQueued = false
        Qt.callLater(function() { root.refresh() })
      }
    }
  }

  ShellIpc {
    target: "standard-librarian.omastage.service"

    function refresh(): string {
      root.refresh()
      return "ok"
    }

    function snapshot(name: string, tag: string): string {
      return root.snapshotCurrent(name, tag) ? "ok" : "busy"
    }

    function restore(slug: string, mode: string): string {
      return root.restoreStage(slug, mode || "smart") ? "ok" : "busy"
    }

    function remove(slug: string): string {
      return root.deleteStage(slug) ? "ok" : "busy"
    }

    function rename(slug: string, newName: string): string {
      return root.renameStage(slug, newName) ? "ok" : "busy"
    }

    function list(): string {
      return JSON.stringify(root.stages)
    }

    function ping(): string {
      return "ok"
    }
  }
}
