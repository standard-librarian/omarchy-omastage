import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Item {
  id: root

  property var stage: ({})
  property bool selected: false
  property bool confirmDelete: false
  property bool busy: false

  signal activated()
  signal restoreClicked(string mode)
  signal updateClicked()
  signal deleteRequested()
  signal deleteConfirmed()
  signal deleteCancelled()

  readonly property string stageSlug: stage && stage.slug ? String(stage.slug) : ""
  readonly property string stageName: stage && stage.name ? String(stage.name) : "Untitled Stage"
  readonly property string stageTag: stage && stage.tag ? String(stage.tag) : ""
  readonly property string stageCwd: stage && stage.cwdSummary ? String(stage.cwdSummary) : ""
  readonly property string stageUpdatedAt: stage && stage.updatedAt ? String(stage.updatedAt) : ""
  readonly property int stageWorkspaceId: stage && stage.workspaceId !== undefined ? Number(stage.workspaceId) : 1
  readonly property int stageWindowCount: stage && stage.windowCount !== undefined ? Number(stage.windowCount) : 0
  readonly property var stageApps: stage && Array.isArray(stage.apps) ? stage.apps : []
  readonly property string thumbnailPath: stage && stage.thumbnailPath ? String(stage.thumbnailPath) : ""
  readonly property url thumbnailUrl: thumbnailPath.length > 0
    ? (Util.fileUrl(thumbnailPath) + (stageUpdatedAt.length > 0 ? ("?v=" + encodeURIComponent(stageUpdatedAt)) : ""))
    : ""

  readonly property bool hovered: cardMouse.containsMouse

  function appGlyph(appName) {
    var key = String(appName || "").toLowerCase()
    var map = {
      "ghostty": "\uf489",
      "alacritty": "\uf489",
      "kitty": "\uf489",
      "foot": "\uf489",
      "wezterm": "\uf489",
      "nvim": "\ue6ae",
      "neovim": "\ue6ae",
      "vim": "\ue62b",
      "code": "\ue70c",
      "vscodium": "\ue70c",
      "cursor": "\ue70c",
      "zed": "\uf121",
      "zen": "\uf269",
      "firefox": "\uf269",
      "chromium": "\uf268",
      "google-chrome": "\uf268",
      "brave": "\uf268",
      "spotify": "\uf1bc",
      "slack": "\uf198",
      "discord": "\uf1ff",
      "obsidian": "\uf249",
      "docker": "\uf308",
      "nautilus": "\uf07b",
      "thunar": "\uf07b",
      "dolphin": "\uf07b",
      "obs": "\uf03d",
      "telegram": "\uf2c6",
      "signal": "\uf086",
      "figma": "\uf1fc"
    }
    return map[key] || "\uf2d0"
  }

  function formatRelativeTime(isoString) {
    if (!isoString) return ""
    var parsed = Date.parse(isoString)
    if (!isFinite(parsed)) return ""
    var diffSec = Math.max(0, Math.floor((Date.now() - parsed) / 1000))
    if (diffSec < 60) return "just now"
    var mins = Math.floor(diffSec / 60)
    if (mins < 60) return mins + "m ago"
    var hrs = Math.floor(mins / 60)
    if (hrs < 24) return hrs + "h ago"
    var days = Math.floor(hrs / 24)
    if (days < 30) return days + "d ago"
    return Math.floor(days / 30) + "mo ago"
  }

  readonly property var visibleApps: stageApps.slice(0, 5)
  readonly property int overflowApps: Math.max(0, stageApps.length - visibleApps.length)
  readonly property int previewTileCount: Math.max(1, Math.min(4, stageWindowCount))

  BorderSurface {
    id: surface
    anchors.fill: parent
    radius: Math.max(Style.cornerRadius, Style.space(8))
    color: root.selected
      ? Util.mix(Commons.Color.menu.background, Commons.Color.menu.selectedBackground, 0.55)
      : Commons.Color.menu.background
    borderSpec: root.selected
      ? Border.flat(Commons.Color.imagePicker.selectedBorder, Math.max(2, Style.space(2)))
      : Border.flat(
          root.hovered ? Commons.Color.imagePicker.selectedBorder : Commons.Color.imagePicker.unselectedBorder,
          Math.max(1, Style.space(1))
        )

    scale: (root.selected && !Style.reduceMotion) ? 1.012 : 1.0

    Behavior on scale {
      enabled: !Style.reduceMotion && root.visible
      NumberAnimation {
        duration: Style.duration(150)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    MouseArea {
      id: cardMouse
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton
      onClicked: root.activated()
      onDoubleClicked: root.restoreClicked("smart")
    }

    ColumnLayout {
      anchors.fill: parent
      anchors.margins: Style.spacing.xl
      spacing: Style.spacing.lg

      // 16:10 Workspace Thumbnail Preview
      BorderSurface {
        id: previewFrame
        Layout.fillWidth: true
        Layout.preferredHeight: Math.round(width * 0.58)
        Layout.minimumHeight: Style.space(138)
        radius: Math.max(Style.cornerRadius, Style.space(6))
        color: Util.alpha(Commons.Color.background, 0.92)
        borderSpec: Border.flat(
          root.selected ? Util.alpha(Commons.Color.accent, 0.45) : Util.alpha(Commons.Color.foreground, 0.14),
          1
        )
        clip: true

        SizedImage {
          id: thumbImage
          anchors.fill: parent
          anchors.margins: 1
          url: root.thumbnailUrl
          crop: true
          visible: root.thumbnailUrl.toString().length > 0 && status === Image.Ready
        }

        // Architectural wireframe fallback when no grim thumbnail exists
        Item {
          id: wireframeFallback
          anchors.fill: parent
          anchors.margins: Style.spacing.xl
          visible: !thumbImage.visible

          // Subtle grid backdrop
          RowLayout {
            anchors.fill: parent
            spacing: Style.spacing.md

            // Primary left pane
            BorderSurface {
              Layout.fillHeight: true
              Layout.fillWidth: true
              Layout.preferredWidth: root.previewTileCount === 1 ? 100 : 58
              radius: Style.space(4)
              color: Util.alpha(Commons.Color.foreground, 0.05)
              borderSpec: Border.flat(Util.alpha(Commons.Color.foreground, 0.16), 1)

              Column {
                anchors.fill: parent
                anchors.margins: Style.spacing.lg
                spacing: Style.spacing.sm

                Rectangle {
                  width: parent.width * 0.42
                  height: Style.space(4)
                  radius: Style.space(2)
                  color: Util.alpha(Commons.Color.accent, 0.55)
                }
                Rectangle {
                  width: parent.width * 0.78
                  height: Style.space(3)
                  radius: Style.space(2)
                  color: Util.alpha(Commons.Color.foreground, 0.18)
                }
                Rectangle {
                  width: parent.width * 0.62
                  height: Style.space(3)
                  radius: Style.space(2)
                  color: Util.alpha(Commons.Color.foreground, 0.12)
                }
              }
            }

            // Secondary stacked right panes
            ColumnLayout {
              visible: root.previewTileCount > 1
              Layout.fillHeight: true
              Layout.fillWidth: true
              Layout.preferredWidth: 42
              spacing: Style.spacing.md

              Repeater {
                model: Math.max(0, root.previewTileCount - 1)
                delegate: BorderSurface {
                  Layout.fillWidth: true
                  Layout.fillHeight: true
                  radius: Style.space(4)
                  color: Util.alpha(Commons.Color.foreground, 0.04)
                  borderSpec: Border.flat(Util.alpha(Commons.Color.foreground, 0.14), 1)

                  Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.margins: Style.spacing.md
                    width: parent.width * 0.5
                    height: Style.space(3)
                    radius: Style.space(2)
                    color: Util.alpha(Commons.Color.foreground, 0.2)
                  }
                }
              }
            }
          }
        }

        // Bottom gradient readability scrim inside thumbnail
        Rectangle {
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          height: Style.space(38)
          gradient: Gradient {
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 1.0; color: Util.alpha(Commons.Color.background, 0.82) }
          }
        }

        // Top-left workspace + window count pills
        Row {
          anchors.left: parent.left
          anchors.top: parent.top
          anchors.margins: Style.spacing.lg
          spacing: Style.spacing.sm

          BorderSurface {
            height: wsText.implicitHeight + Style.spacing.sm * 2
            width: wsText.implicitWidth + Style.spacing.lg * 2
            radius: Style.space(4)
            color: Util.alpha(Commons.Color.background, 0.84)
            borderSpec: Border.flat(Util.alpha(Commons.Color.accent, 0.55), 1)

            Text {
              id: wsText
              anchors.centerIn: parent
              text: "WS " + root.stageWorkspaceId
              textFormat: Text.PlainText
              color: Commons.Color.accent
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }

          BorderSurface {
            height: countText.implicitHeight + Style.spacing.sm * 2
            width: countText.implicitWidth + Style.spacing.lg * 2
            radius: Style.space(4)
            color: Util.alpha(Commons.Color.background, 0.84)
            borderSpec: Border.flat(Util.alpha(Commons.Color.foreground, 0.2), 1)

            Text {
              id: countText
              anchors.centerIn: parent
              text: root.stageWindowCount + (root.stageWindowCount === 1 ? " win" : " wins")
              textFormat: Text.PlainText
              color: Commons.Color.imagePicker.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
          }
        }

        // Top-right tag pill
        BorderSurface {
          visible: root.stageTag.length > 0
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: Style.spacing.lg
          height: tagText.implicitHeight + Style.spacing.sm * 2
          width: tagText.implicitWidth + Style.spacing.lg * 2
          radius: Style.space(4)
          color: Util.alpha(Commons.Color.accent, 0.22)
          borderSpec: Border.flat(Commons.Color.accent, 1)

          Text {
            id: tagText
            anchors.centerIn: parent
            text: root.stageTag
            textFormat: Text.PlainText
            color: Commons.Color.menu.text
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }
      }

      // Title + Relative Timestamp
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.spacing.md

        Text {
          Layout.fillWidth: true
          text: root.stageName
          textFormat: Text.PlainText
          elide: Text.ElideRight
          color: root.selected ? Commons.Color.menu.selectedText : Commons.Color.menu.text
          font.family: Style.font.family
          font.pixelSize: Style.font.title
          font.bold: true
        }

        Text {
          text: root.formatRelativeTime(root.stageUpdatedAt)
          textFormat: Text.PlainText
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }

      // Primary Workspace Directory Summary
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.spacing.md

        Text {
          text: "\uf07c"
          textFormat: Text.PlainText
          color: root.stageCwd.length > 0 ? Commons.Color.accent : Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
        }

        Text {
          Layout.fillWidth: true
          text: root.stageCwd.length > 0 ? root.stageCwd : "No project directory captured"
          textFormat: Text.PlainText
          elide: Text.ElideMiddle
          color: root.stageCwd.length > 0 ? Commons.Color.menu.text : Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
        }
      }

      // Nerd Font App Icon Strip
      Flow {
        Layout.fillWidth: true
        Layout.minimumHeight: Style.space(24)
        spacing: Style.spacing.sm

        Repeater {
          model: root.visibleApps
          delegate: BorderSurface {
            required property var modelData
            height: appRow.implicitHeight + Style.spacing.xs * 2
            width: appRow.implicitWidth + Style.spacing.lg * 2
            radius: Style.space(4)
            color: Util.alpha(Commons.Color.foreground, 0.06)
            borderSpec: Border.flat(Util.alpha(Commons.Color.foreground, 0.14), 1)

            Row {
              id: appRow
              anchors.centerIn: parent
              spacing: Style.spacing.sm

              Text {
                text: root.appGlyph(modelData)
                textFormat: Text.PlainText
                color: Commons.Color.accent
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }

              Text {
                text: String(modelData)
                textFormat: Text.PlainText
                color: Commons.Color.menu.text
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }
          }
        }

        BorderSurface {
          visible: root.overflowApps > 0
          height: overflowText.implicitHeight + Style.spacing.xs * 2
          width: overflowText.implicitWidth + Style.spacing.lg * 2
          radius: Style.space(4)
          color: Util.alpha(Commons.Color.foreground, 0.06)
          borderSpec: Border.flat(Util.alpha(Commons.Color.foreground, 0.14), 1)

          Text {
            id: overflowText
            anchors.centerIn: parent
            text: "+" + root.overflowApps
            textFormat: Text.PlainText
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }
      }

      // Action Row (Normal vs 2-step Delete Confirmation)
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.spacing.md
        visible: !root.confirmDelete

        BorderSurface {
          id: restoreBtn
          Layout.fillWidth: true
          implicitHeight: Style.spacing.controlHeight
          radius: Math.max(Style.cornerRadius, Style.space(4))
          color: restoreMouse.containsMouse
            ? Util.alpha(Commons.Color.accent, 0.28)
            : Util.alpha(Commons.Color.accent, root.selected ? 0.18 : 0.10)
          borderSpec: Border.flat(
            (restoreMouse.containsMouse || root.selected) ? Commons.Color.accent : Util.alpha(Commons.Color.accent, 0.35),
            1
          )

          Text {
            anchors.centerIn: parent
            text: "\uf04b Restore"
            textFormat: Text.PlainText
            color: Commons.Color.menu.text
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.bold: true
          }

          MouseArea {
            id: restoreMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: !root.busy
            cursorShape: Qt.PointingHandCursor
            onClicked: function(mouse) {
              root.restoreClicked((mouse.modifiers & Qt.ShiftModifier) ? "fresh" : "smart")
            }
          }
        }

        BorderSurface {
          id: updateBtn
          implicitWidth: updateLabel.implicitWidth + Style.spacing.xl * 2
          implicitHeight: Style.spacing.controlHeight
          radius: Math.max(Style.cornerRadius, Style.space(4))
          color: updateMouse.containsMouse ? Style.hoverFill : Style.normalFill
          borderSpec: Border.controlSpec(updateMouse.containsMouse ? "hover" : "normal", Commons.Color.menu.text, Commons.Color.accent)

          Text {
            id: updateLabel
            anchors.centerIn: parent
            text: "\uf021 Update"
            textFormat: Text.PlainText
            color: Commons.Color.menu.text
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          MouseArea {
            id: updateMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: !root.busy
            cursorShape: Qt.PointingHandCursor
            onClicked: root.updateClicked()
          }
        }

        BorderSurface {
          id: deleteBtn
          implicitWidth: deleteLabel.implicitWidth + Style.spacing.xl * 2
          implicitHeight: Style.spacing.controlHeight
          radius: Math.max(Style.cornerRadius, Style.space(4))
          color: deleteMouse.containsMouse ? Util.alpha(Commons.Color.urgent, 0.22) : Style.normalFill
          borderSpec: deleteMouse.containsMouse
            ? Border.flat(Commons.Color.urgent, 1)
            : Border.controlSpec("normal", Commons.Color.menu.text, Commons.Color.accent)

          Text {
            id: deleteLabel
            anchors.centerIn: parent
            text: "\uf1f8"
            textFormat: Text.PlainText
            color: deleteMouse.containsMouse ? Commons.Color.urgent : Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          MouseArea {
            id: deleteMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: !root.busy
            cursorShape: Qt.PointingHandCursor
            onClicked: root.deleteRequested()
          }
        }
      }

      // 2-Step Inline Delete Confirmation Row
      RowLayout {
        Layout.fillWidth: true
        spacing: Style.spacing.md
        visible: root.confirmDelete

        Text {
          Layout.fillWidth: true
          text: "Delete stage?"
          textFormat: Text.PlainText
          color: Commons.Color.urgent
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          font.bold: true
        }

        BorderSurface {
          implicitWidth: confirmYesText.implicitWidth + Style.spacing.xl * 2
          implicitHeight: Style.spacing.controlHeight
          radius: Math.max(Style.cornerRadius, Style.space(4))
          color: confirmYesMouse.containsMouse
            ? Util.alpha(Commons.Color.urgent, 0.36)
            : Util.alpha(Commons.Color.urgent, 0.22)
          borderSpec: Border.flat(Commons.Color.urgent, 1)

          Text {
            id: confirmYesText
            anchors.centerIn: parent
            text: "Delete"
            textFormat: Text.PlainText
            color: Commons.Color.menu.text
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            font.bold: true
          }

          MouseArea {
            id: confirmYesMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: !root.busy
            cursorShape: Qt.PointingHandCursor
            onClicked: root.deleteConfirmed()
          }
        }

        BorderSurface {
          implicitWidth: confirmCancelText.implicitWidth + Style.spacing.xl * 2
          implicitHeight: Style.spacing.controlHeight
          radius: Math.max(Style.cornerRadius, Style.space(4))
          color: confirmCancelMouse.containsMouse ? Style.hoverFill : Style.normalFill
          borderSpec: Border.controlSpec(confirmCancelMouse.containsMouse ? "hover" : "normal", Commons.Color.menu.text, Commons.Color.accent)

          Text {
            id: confirmCancelText
            anchors.centerIn: parent
            text: "Cancel"
            textFormat: Text.PlainText
            color: Commons.Color.menu.text
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          MouseArea {
            id: confirmCancelMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.deleteCancelled()
          }
        }
      }
    }
  }
}
