import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "components" as Components

Item {
  id: root

  property var shell: null
  property var manifest: null
  property string omarchyPath: ""
  property bool opened: false

  readonly property var stageService: shell ? shell.serviceFor("standard-librarian.omastage") : null

  property string filterText: ""
  property string selectedTag: "All"
  property int selectedIndex: 0
  property bool createDrawerOpen: false
  property string confirmDeleteSlug: ""
  property bool reopenAfterSnapshot: false
  property string pendingSnapshotName: ""
  property string pendingSnapshotTag: ""
  property string pendingSnapshotSlug: ""

  readonly property var allStages: (stageService && Array.isArray(stageService.stages)) ? stageService.stages : []
  readonly property bool isBusy: stageService ? Boolean(stageService.busy) : false
  readonly property string statusText: stageService ? String(stageService.statusMessage || "") : ""
  readonly property string errorText: stageService ? String(stageService.lastError || "") : ""

  readonly property var availableTags: {
    var tags = ["All"]
    var seen = ({ "all": true })
    for (var i = 0; i < allStages.length; i++) {
      var raw = String((allStages[i] && allStages[i].tag) || "").trim()
      if (!raw) continue
      var key = raw.toLowerCase()
      if (!seen[key]) {
        seen[key] = true
        tags.push(raw)
      }
    }
    return tags
  }

  function fuzzyMatch(query, candidate) {
    var q = String(query || "").trim().toLowerCase()
    if (!q) return true
    var text = String(candidate || "").toLowerCase()
    if (text.indexOf(q) >= 0) return true
    var qi = 0
    for (var ti = 0; ti < text.length && qi < q.length; ti++) {
      if (text.charAt(ti) === q.charAt(qi)) qi++
    }
    return qi === q.length
  }

  readonly property var filteredStages: {
    var result = []
    var activeTag = String(selectedTag || "All").toLowerCase()
    for (var i = 0; i < allStages.length; i++) {
      var stage = allStages[i]
      if (!stage) continue
      if (activeTag !== "all") {
        var stTag = String(stage.tag || "").trim().toLowerCase()
        if (stTag !== activeTag) continue
      }
      var appsJoined = Array.isArray(stage.apps) ? stage.apps.join(" ") : ""
      var haystack = [stage.name || "", stage.tag || "", stage.cwdSummary || "", appsJoined].join(" ")
      if (fuzzyMatch(filterText, haystack)) {
        result.push(stage)
      }
    }
    return result
  }

  onFilteredStagesChanged: {
    if (filteredStages.length === 0) {
      selectedIndex = 0
    } else if (selectedIndex >= filteredStages.length) {
      selectedIndex = filteredStages.length - 1
    } else if (selectedIndex < 0) {
      selectedIndex = 0
    }
    if (confirmDeleteSlug.length > 0 && currentStageSlug() !== confirmDeleteSlug) {
      confirmDeleteSlug = ""
    }
  }

  function currentStage() {
    if (filteredStages.length === 0) return null
    var idx = Math.max(0, Math.min(selectedIndex, filteredStages.length - 1))
    return filteredStages[idx]
  }

  function currentStageSlug() {
    var st = currentStage()
    return st && st.slug ? String(st.slug) : ""
  }

  function open(payloadJson) {
    var payload = null
    if (payloadJson && String(payloadJson).trim().length > 0) {
      try { payload = JSON.parse(String(payloadJson)) } catch (e) { payload = null }
    }
    root.filterText = ""
    root.selectedTag = "All"
    root.selectedIndex = 0
    root.confirmDeleteSlug = ""
    root.createDrawerOpen = Boolean(payload && payload.mode === "snapshot")
    root.opened = true
    if (root.stageService) {
      root.stageService.clearMessages()
      root.stageService.refresh()
    }
    Qt.callLater(function() {
      if (root.createDrawerOpen) {
        snapshotNameInput.text = ""
        snapshotTagInput.text = ""
        snapshotNameInput.forceActiveFocus()
      } else {
        keyRoot.forceActiveFocus()
      }
    })
  }

  function close() {
    root.confirmDeleteSlug = ""
    root.createDrawerOpen = false
    root.opened = false
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open("{}")
  }

  function openCreateDrawer() {
    root.confirmDeleteSlug = ""
    root.createDrawerOpen = true
    snapshotNameInput.text = ""
    snapshotTagInput.text = root.selectedTag !== "All" ? root.selectedTag : ""
    Qt.callLater(function() { snapshotNameInput.forceActiveFocus() })
  }

  function closeCreateDrawer() {
    root.createDrawerOpen = false
    Qt.callLater(function() { keyRoot.forceActiveFocus() })
  }

  // Temporarily hide the overlay so grim captures the actual Hyprland workspace
  // behind OmaStage instead of the overlay itself, then reopen cleanly.
  function beginSnapshot(name, tag, slug) {
    if (!root.stageService || root.isBusy) return
    root.pendingSnapshotName = String(name || "").trim()
    root.pendingSnapshotTag = String(tag || "").trim()
    root.pendingSnapshotSlug = String(slug || "").trim()
    root.reopenAfterSnapshot = true
    root.createDrawerOpen = false
    root.confirmDeleteSlug = ""
    root.opened = false
    captureDelayTimer.restart()
  }

  function restoreSelected(mode) {
    var st = currentStage()
    if (!st || !st.slug || !root.stageService) return
    root.close()
    root.stageService.restoreStage(String(st.slug), mode || "smart")
  }

  function restoreBySlug(slug, mode) {
    if (!slug || !root.stageService) return
    root.close()
    root.stageService.restoreStage(String(slug), mode || "smart")
  }

  function updateStageSnapshot(stageObj) {
    if (!stageObj || !stageObj.slug) return
    root.beginSnapshot(stageObj.name || stageObj.slug, stageObj.tag || "", stageObj.slug)
  }

  function requestDelete(slug) {
    if (!slug) return
    if (root.confirmDeleteSlug === slug) {
      root.confirmDelete(slug)
    } else {
      root.confirmDeleteSlug = slug
    }
  }

  function confirmDelete(slug) {
    if (!slug || !root.stageService) return
    root.confirmDeleteSlug = ""
    root.stageService.deleteStage(slug)
  }

  function moveSelection(delta) {
    var count = root.filteredStages.length
    if (count === 0) return
    root.confirmDeleteSlug = ""
    var next = root.selectedIndex + delta
    if (next < 0) next = count - 1
    else if (next >= count) next = 0
    root.selectedIndex = next
    stageGrid.positionViewAtIndex(next, GridView.Contain)
  }

  Timer {
    id: captureDelayTimer
    interval: 180
    repeat: false
    onTriggered: {
      if (root.stageService) {
        root.stageService.snapshotCurrent(
          root.pendingSnapshotName,
          root.pendingSnapshotTag,
          root.pendingSnapshotSlug
        )
      }
    }
  }

  Connections {
    target: root.stageService
    function onSnapshotFinished(ok, stage, message) {
      if (root.reopenAfterSnapshot) {
        root.reopenAfterSnapshot = false
        root.opened = true
        Qt.callLater(function() { keyRoot.forceActiveFocus() })
      }
    }
  }

  ShellIpc {
    target: "standard-librarian.omastage"

    function open(payloadJson: string): string {
      root.open(payloadJson)
      return "ok"
    }

    function close(): string {
      root.close()
      return "ok"
    }

    function toggle(): string {
      root.toggle()
      return "ok"
    }

    function state(): string {
      return root.opened ? "open" : "closed"
    }

    function ping(): string {
      return "ok"
    }
  }

  OverlayWindow {
    id: overlayWindow
    shown: root.opened
    WlrLayershell.namespace: "omarchy-omastage"

    // Fullscreen darkened theme scrim
    Rectangle {
      id: scrim
      anchors.fill: parent
      color: Commons.Color.menu.scrim

      MouseArea {
        anchors.fill: parent
        onClicked: root.close()
      }

      FocusScope {
        id: keyRoot
        anchors.fill: parent
        focus: root.opened

        Keys.onPressed: function(event) {
          var key = event.key
          var hasShift = Boolean(event.modifiers & Qt.ShiftModifier)
          var hasCtrl = Boolean(event.modifiers & Qt.ControlModifier)

          if (key === Qt.Key_Escape) {
            if (root.confirmDeleteSlug.length > 0) {
              root.confirmDeleteSlug = ""
            } else if (root.createDrawerOpen) {
              root.closeCreateDrawer()
            } else if (root.filterText.length > 0) {
              root.filterText = ""
              searchField.text = ""
            } else {
              root.close()
            }
            event.accepted = true
            return
          }

          // When typing in snapshot drawer inputs, let inputs handle text keys.
          if (root.createDrawerOpen) return

          // When typing in search box, allow navigation & restore shortcuts through.
          var searchFocused = searchField.activeFocus
          if (key === Qt.Key_Tab) {
            root.moveSelection(hasShift ? -1 : 1)
            event.accepted = true
            return
          }
          if (key === Qt.Key_Backtab) {
            root.moveSelection(-1)
            event.accepted = true
            return
          }
          if (key === Qt.Key_Return || key === Qt.Key_Enter) {
            if (root.confirmDeleteSlug.length > 0) {
              root.confirmDelete(root.confirmDeleteSlug)
            } else {
              root.restoreSelected(hasShift ? "fresh" : "smart")
            }
            event.accepted = true
            return
          }

          if (searchFocused) {
            if (key === Qt.Key_Down) {
              keyRoot.forceActiveFocus()
              root.moveSelection(1)
              event.accepted = true
            }
            return
          }

          if (key === Qt.Key_Left || key === Qt.Key_H) {
            root.moveSelection(-1)
            event.accepted = true
          } else if (key === Qt.Key_Right || key === Qt.Key_L) {
            root.moveSelection(1)
            event.accepted = true
          } else if (key === Qt.Key_Up || key === Qt.Key_K) {
            root.moveSelection(-stageGrid.columns)
            event.accepted = true
          } else if (key === Qt.Key_Down || key === Qt.Key_J) {
            root.moveSelection(stageGrid.columns)
            event.accepted = true
          } else if (key === Qt.Key_Slash || (hasCtrl && key === Qt.Key_F)) {
            searchField.forceActiveFocus()
            event.accepted = true
          } else if (key === Qt.Key_S) {
            root.openCreateDrawer()
            event.accepted = true
          } else if (key === Qt.Key_U) {
            var current = root.currentStage()
            if (current) root.updateStageSnapshot(current)
            event.accepted = true
          } else if (key === Qt.Key_D || key === Qt.Key_Delete) {
            var slug = root.currentStageSlug()
            if (slug) root.requestDelete(slug)
            event.accepted = true
          }
        }

        // Main Centered Showcase Shell
        Item {
          id: shellContainer
          width: Math.min(parent.width - Style.space(56), Style.space(1260))
          height: Math.min(parent.height - Style.space(56), Style.space(820))
          anchors.centerIn: parent
          anchors.verticalCenterOffset: root.opened ? 0 : Style.space(14)

          opacity: root.opened ? 1.0 : 0.0

          Behavior on opacity {
            enabled: !Style.reduceMotion && overlayWindow.visible
            NumberAnimation {
              duration: Style.duration(170)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }

          Behavior on anchors.verticalCenterOffset {
            enabled: !Style.reduceMotion && overlayWindow.visible
            NumberAnimation {
              duration: Style.duration(170)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }

          // Block scrim clicks inside main panel area
          MouseArea {
            anchors.fill: parent
            onClicked: function(mouse) { mouse.accepted = true }
          }

          ColumnLayout {
            anchors.fill: parent
            spacing: Style.spacing.panelGap

            // Top Header Bar
            BorderSurface {
              id: headerBar
              Layout.fillWidth: true
              implicitHeight: headerColumn.implicitHeight + Style.spacing.panelPadding * 2
              radius: Math.max(Style.cornerRadius, Style.space(8))
              color: Commons.Color.menu.background
              borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.menu.border, Math.max(1, Style.space(1)))

              ColumnLayout {
                id: headerColumn
                anchors.fill: parent
                anchors.margins: Style.spacing.panelPadding
                spacing: Style.spacing.lg

                // Row 1: Brand + Search + Snapshot CTA
                RowLayout {
                  Layout.fillWidth: true
                  spacing: Style.spacing.xl

                  RowLayout {
                    spacing: Style.spacing.md

                    BorderSurface {
                      implicitWidth: Style.space(30)
                      implicitHeight: Style.space(30)
                      radius: Math.max(Style.cornerRadius, Style.space(6))
                      color: Util.alpha(Commons.Color.accent, 0.16)
                      borderSpec: Border.flat(Commons.Color.accent, 1)

                      Text {
                        anchors.centerIn: parent
                        text: "\uf009"
                        textFormat: Text.PlainText
                        color: Commons.Color.accent
                        font.family: Style.font.family
                        font.pixelSize: Style.font.icon
                      }
                    }

                    ColumnLayout {
                      spacing: Style.spacing.xxs

                      RowLayout {
                        spacing: Style.spacing.md

                        Text {
                          text: "OmaStage"
                          textFormat: Text.PlainText
                          color: Commons.Color.menu.text
                          font.family: Style.font.family
                          font.pixelSize: Style.font.heading
                          font.bold: true
                        }

                        BorderSurface {
                          implicitWidth: stageCountLabel.implicitWidth + Style.spacing.lg * 2
                          implicitHeight: stageCountLabel.implicitHeight + Style.spacing.xs * 2
                          radius: Style.space(4)
                          color: Util.alpha(Commons.Color.foreground, 0.08)
                          borderSpec: Border.flat(Util.alpha(Commons.Color.foreground, 0.16), 1)

                          Text {
                            id: stageCountLabel
                            anchors.centerIn: parent
                            text: root.filteredStages.length + " / " + root.allStages.length
                            textFormat: Text.PlainText
                            color: Commons.Color.muted
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                          }
                        }
                      }

                      Text {
                        text: "Hyprland workspace snapshots & project switcher"
                        textFormat: Text.PlainText
                        color: Commons.Color.muted
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }

                  TextField {
                    id: searchField
                    Layout.fillWidth: true
                    Layout.maximumWidth: Style.space(420)
                    placeholderText: "Search stages, repos, or apps... (/)"
                    text: root.filterText
                    onTextChanged: root.filterText = text
                    Keys.onEscapePressed: {
                      if (text.length > 0) {
                        text = ""
                      } else {
                        keyRoot.forceActiveFocus()
                      }
                    }
                  }

                  BorderSurface {
                    id: snapshotBtn
                    implicitWidth: snapshotBtnRow.implicitWidth + Style.spacing.xxl * 2
                    implicitHeight: Style.space(34)
                    radius: Math.max(Style.cornerRadius, Style.space(6))
                    color: root.createDrawerOpen || snapshotBtnMouse.containsMouse
                      ? Util.alpha(Commons.Color.accent, 0.28)
                      : Util.alpha(Commons.Color.accent, 0.16)
                    borderSpec: Border.flat(Commons.Color.accent, 1)

                    Row {
                      id: snapshotBtnRow
                      anchors.centerIn: parent
                      spacing: Style.spacing.md

                      Text {
                        text: root.createDrawerOpen ? "\uf00d" : "\uf030"
                        textFormat: Text.PlainText
                        color: Commons.Color.accent
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                      }

                      Text {
                        text: root.createDrawerOpen ? "Cancel" : "+ Snapshot Current"
                        textFormat: Text.PlainText
                        color: Commons.Color.menu.text
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                        font.bold: true
                      }
                    }

                    MouseArea {
                      id: snapshotBtnMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      enabled: !root.isBusy
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        if (root.createDrawerOpen) root.closeCreateDrawer()
                        else root.openCreateDrawer()
                      }
                    }
                  }
                }

                // Row 2: Project Tag Filter Pills
                RowLayout {
                  Layout.fillWidth: true
                  spacing: Style.spacing.md

                  Text {
                    text: "Tags:"
                    textFormat: Text.PlainText
                    color: Commons.Color.muted
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                  }

                  Flow {
                    Layout.fillWidth: true
                    spacing: Style.spacing.md

                    Repeater {
                      model: root.availableTags
                      delegate: BorderSurface {
                        required property string modelData
                        readonly property bool active: root.selectedTag.toLowerCase() === modelData.toLowerCase()

                        implicitWidth: pillLabel.implicitWidth + Style.spacing.xl * 2
                        implicitHeight: Style.space(24)
                        radius: Style.space(4)
                        color: active
                          ? Util.alpha(Commons.Color.accent, 0.22)
                          : (pillMouse.containsMouse ? Style.hoverFill : Style.normalFill)
                        borderSpec: active
                          ? Border.flat(Commons.Color.accent, 1)
                          : Border.controlSpec(pillMouse.containsMouse ? "hover" : "normal", Commons.Color.menu.text, Commons.Color.accent)

                        Text {
                          id: pillLabel
                          anchors.centerIn: parent
                          text: modelData
                          textFormat: Text.PlainText
                          color: active ? Commons.Color.menu.selectedText : Commons.Color.menu.text
                          font.family: Style.font.family
                          font.pixelSize: Style.font.caption
                          font.bold: active
                        }

                        MouseArea {
                          id: pillMouse
                          anchors.fill: parent
                          hoverEnabled: true
                          cursorShape: Qt.PointingHandCursor
                          onClicked: {
                            root.selectedTag = modelData
                            root.selectedIndex = 0
                            keyRoot.forceActiveFocus()
                          }
                        }
                      }
                    }
                  }
                }

                // Quick-Create Snapshot Drawer
                BorderSurface {
                  id: createDrawer
                  Layout.fillWidth: true
                  visible: root.createDrawerOpen
                  implicitHeight: createDrawerContent.implicitHeight + Style.spacing.xl * 2
                  radius: Math.max(Style.cornerRadius, Style.space(6))
                  color: Util.alpha(Commons.Color.accent, 0.07)
                  borderSpec: Border.flat(Util.alpha(Commons.Color.accent, 0.5), 1)
                  clip: true

                  opacity: root.createDrawerOpen ? 1.0 : 0.0
                  Behavior on opacity {
                    enabled: !Style.reduceMotion && overlayWindow.visible
                    NumberAnimation {
                      duration: Style.duration(150)
                      easing.type: Easing.Bezier
                      easing.bezierCurve: Style.easeOut
                    }
                  }

                  ColumnLayout {
                    id: createDrawerContent
                    anchors.fill: parent
                    anchors.margins: Style.spacing.xl
                    spacing: Style.spacing.lg

                    RowLayout {
                      Layout.fillWidth: true
                      spacing: Style.spacing.lg

                      TextField {
                        id: snapshotNameInput
                        Layout.fillWidth: true
                        Layout.preferredWidth: 3
                        placeholderText: "Stage name (e.g. Acme SaaS API, Docs Sprint)..."
                        onAccepted: root.beginSnapshot(snapshotNameInput.text, snapshotTagInput.text, "")
                        Keys.onEscapePressed: root.closeCreateDrawer()
                      }

                      TextField {
                        id: snapshotTagInput
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1.4
                        placeholderText: "Tag (Work, OSS, Focus)"
                        onAccepted: root.beginSnapshot(snapshotNameInput.text, snapshotTagInput.text, "")
                        Keys.onEscapePressed: root.closeCreateDrawer()
                      }

                      BorderSurface {
                        implicitWidth: captureLabel.implicitWidth + Style.spacing.xxl * 2
                        implicitHeight: Style.space(32)
                        radius: Math.max(Style.cornerRadius, Style.space(5))
                        color: captureBtnMouse.containsMouse
                          ? Util.alpha(Commons.Color.accent, 0.36)
                          : Util.alpha(Commons.Color.accent, 0.24)
                        borderSpec: Border.flat(Commons.Color.accent, 1)

                        Text {
                          id: captureLabel
                          anchors.centerIn: parent
                          text: "\uf0c7 Capture Workspace"
                          textFormat: Text.PlainText
                          color: Commons.Color.menu.text
                          font.family: Style.font.family
                          font.pixelSize: Style.font.bodySmall
                          font.bold: true
                        }

                        MouseArea {
                          id: captureBtnMouse
                          anchors.fill: parent
                          hoverEnabled: true
                          enabled: !root.isBusy
                          cursorShape: Qt.PointingHandCursor
                          onClicked: root.beginSnapshot(snapshotNameInput.text, snapshotTagInput.text, "")
                        }
                      }
                    }

                    RowLayout {
                      Layout.fillWidth: true
                      spacing: Style.spacing.md

                      Text {
                        text: "Quick tags:"
                        textFormat: Text.PlainText
                        color: Commons.Color.muted
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                      }

                      Repeater {
                        model: ["Work", "OSS", "Focus", "Lab"]
                        delegate: BorderSurface {
                          required property string modelData
                          implicitWidth: quickTagLabel.implicitWidth + Style.spacing.lg * 2
                          implicitHeight: Style.space(22)
                          radius: Style.space(4)
                          color: snapshotTagInput.text.toLowerCase() === modelData.toLowerCase()
                            ? Util.alpha(Commons.Color.accent, 0.22)
                            : Style.normalFill
                          borderSpec: Border.controlSpec(
                            quickTagMouse.containsMouse ? "hover" : "normal",
                            Commons.Color.menu.text,
                            Commons.Color.accent
                          )

                          Text {
                            id: quickTagLabel
                            anchors.centerIn: parent
                            text: modelData
                            textFormat: Text.PlainText
                            color: Commons.Color.menu.text
                            font.family: Style.font.family
                            font.pixelSize: Style.font.caption
                          }

                          MouseArea {
                            id: quickTagMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: snapshotTagInput.text = modelData
                          }
                        }
                      }

                      Item { Layout.fillWidth: true }

                      Text {
                        text: "Overlay hides briefly to snap a clean workspace preview"
                        textFormat: Text.PlainText
                        color: Commons.Color.muted
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }
                }
              }
            }

            // Stage Card Showcase Grid OR Empty State
            Item {
              Layout.fillWidth: true
              Layout.fillHeight: true

              GridView {
                id: stageGrid
                anchors.fill: parent
                visible: root.filteredStages.length > 0
                clip: true

                readonly property int minCardWidth: Style.space(340)
                readonly property int columns: Math.max(1, Math.min(4, Math.floor((width + Style.spacing.panelGap) / (minCardWidth + Style.spacing.panelGap))))
                readonly property int cardGap: Style.spacing.panelGap

                cellWidth: Math.floor((width + cardGap) / columns)
                cellHeight: Math.max(Style.space(326), Math.round((cellWidth - cardGap) * 0.58) + Style.space(166))
                model: root.filteredStages
                currentIndex: root.selectedIndex
                boundsBehavior: Flickable.StopAtBounds

                delegate: Item {
                  required property var modelData
                  required property int index

                  width: stageGrid.cellWidth
                  height: stageGrid.cellHeight

                  Components.StageCard {
                    anchors.fill: parent
                    anchors.rightMargin: stageGrid.cardGap
                    anchors.bottomMargin: stageGrid.cardGap
                    stage: modelData
                    selected: index === root.selectedIndex
                    confirmDelete: root.confirmDeleteSlug.length > 0 && root.confirmDeleteSlug === String(modelData.slug || "")
                    busy: root.isBusy

                    onActivated: {
                      root.selectedIndex = index
                      root.confirmDeleteSlug = ""
                      keyRoot.forceActiveFocus()
                    }
                    onRestoreClicked: function(mode) {
                      root.selectedIndex = index
                      root.restoreBySlug(String(modelData.slug || ""), mode)
                    }
                    onUpdateClicked: {
                      root.selectedIndex = index
                      root.updateStageSnapshot(modelData)
                    }
                    onDeleteRequested: {
                      root.selectedIndex = index
                      root.requestDelete(String(modelData.slug || ""))
                    }
                    onDeleteConfirmed: root.confirmDelete(String(modelData.slug || ""))
                    onDeleteCancelled: root.confirmDeleteSlug = ""
                  }
                }
              }

              // Empty State
              BorderSurface {
                visible: root.filteredStages.length === 0
                anchors.centerIn: parent
                width: Math.min(parent.width, Style.space(520))
                implicitHeight: emptyCol.implicitHeight + Style.spacing.huge * 2
                radius: Math.max(Style.cornerRadius, Style.space(8))
                color: Commons.Color.menu.background
                borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.menu.border, 1)

                ColumnLayout {
                  id: emptyCol
                  anchors.fill: parent
                  anchors.margins: Style.spacing.huge
                  spacing: Style.spacing.xl

                  Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: root.allStages.length === 0 ? "\uf030" : "\uf002"
                    textFormat: Text.PlainText
                    color: Commons.Color.accent
                    font.family: Style.font.family
                    font.pixelSize: Style.font.display
                  }

                  Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: root.allStages.length === 0
                      ? "No workspace stages saved yet"
                      : "No stages match your filter"
                    textFormat: Text.PlainText
                    color: Commons.Color.menu.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.heading
                    font.bold: true
                  }

                  Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    text: root.allStages.length === 0
                      ? "Press S to snapshot your active Hyprland workspace — including live terminal project directories and a preview thumbnail."
                      : "Try clearing the search query or switching back to the All tag."
                    textFormat: Text.PlainText
                    color: Commons.Color.muted
                    font.family: Style.font.family
                    font.pixelSize: Style.font.body
                  }

                  BorderSurface {
                    Layout.alignment: Qt.AlignHCenter
                    implicitWidth: emptyActionText.implicitWidth + Style.spacing.huge * 2
                    implicitHeight: Style.space(34)
                    radius: Math.max(Style.cornerRadius, Style.space(6))
                    color: emptyActionMouse.containsMouse
                      ? Util.alpha(Commons.Color.accent, 0.30)
                      : Util.alpha(Commons.Color.accent, 0.18)
                    borderSpec: Border.flat(Commons.Color.accent, 1)

                    Text {
                      id: emptyActionText
                      anchors.centerIn: parent
                      text: root.allStages.length === 0 ? "Snapshot Current Workspace (S)" : "Reset Filters"
                      textFormat: Text.PlainText
                      color: Commons.Color.menu.text
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: true
                    }

                    MouseArea {
                      id: emptyActionMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        if (root.allStages.length === 0) {
                          root.openCreateDrawer()
                        } else {
                          root.filterText = ""
                          searchField.text = ""
                          root.selectedTag = "All"
                        }
                      }
                    }
                  }
                }
              }
            }

            // Bottom Footer: Live Status + Keyboard Cheatsheet
            BorderSurface {
              Layout.fillWidth: true
              implicitHeight: footerRow.implicitHeight + Style.spacing.lg * 2
              radius: Math.max(Style.cornerRadius, Style.space(6))
              color: Commons.Color.menu.background
              borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.menu.border, 1)

              RowLayout {
                id: footerRow
                anchors.fill: parent
                anchors.leftMargin: Style.spacing.panelPadding
                anchors.rightMargin: Style.spacing.panelPadding
                anchors.topMargin: Style.spacing.lg
                anchors.bottomMargin: Style.spacing.lg
                spacing: Style.spacing.xl

                Text {
                  Layout.fillWidth: true
                  elide: Text.ElideRight
                  textFormat: Text.PlainText
                  text: root.errorText.length > 0
                    ? ("Error: " + root.errorText)
                    : (root.isBusy
                        ? (root.statusText.length > 0 ? root.statusText : "Working...")
                        : (root.statusText.length > 0 ? root.statusText : "Ready · zero idle background CPU"))
                  color: root.errorText.length > 0
                    ? Commons.Color.urgent
                    : (root.isBusy ? Commons.Color.warning : Commons.Color.muted)
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }

                Text {
                  text: "←/→ Select   Enter Restore   Shift+Enter Fresh   S Snapshot   U Update   D Delete   / Search   Esc Close"
                  textFormat: Text.PlainText
                  color: Commons.Color.muted
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }
              }
            }
          }
        }
      }
    }
  }
}
