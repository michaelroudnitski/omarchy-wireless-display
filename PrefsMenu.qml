import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Management sheet for Pins and Hidden displays, opened from the Wireless
// Display popout. Pure view: takes already-normalized record lists and emits
// semantic requests back to the owning Panel, which persists them.
//
// Sized by its caller (normally anchors.fill on the overlay host). The header
// stays fixed at the top; the remaining height is a bounded scroll area so a
// long hidden list never clips the bottom of the card.
Item {
  id: root

  property var bar: null
  // Arrays of { key, name, protocol } records.
  property var pinItems: []
  property var hiddenItems: []

  signal closeRequested()
  signal unpinRequested(var item)
  signal unhideRequested(var item)
  signal unhideAllRequested()

  readonly property color fg: bar && bar.foreground ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(fg, 1.45)
  readonly property string fontFamily: bar && bar.fontFamily ? bar.fontFamily : Style.font.family

  Shortcut {
    sequence: "Escape"
    enabled: root.visible
    onActivated: root.closeRequested()
  }

  Rectangle {
    anchors.fill: parent
    color: Commons.Color.popups.background
    radius: Style.cornerRadius
  }

  // Blocks clicks (and hover highlights) on display rows underneath while open.
  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
  }

  Column {
    id: headerColumn
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.top
    spacing: Style.spacing.sm

    Item {
      width: parent.width
      implicitHeight: Math.max(titleText.implicitHeight, closeButton.implicitHeight)
      height: implicitHeight

      Text {
        id: titleText
        anchors.left: parent.left
        anchors.right: closeButton.left
        anchors.rightMargin: Style.spacing.controlGap
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: root.hiddenItems.length > 0
          ? "Pins & hidden (" + root.hiddenItems.length + " hidden)"
          : "Pins & hidden"
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        font.bold: true
        elide: Text.ElideRight
      }

      Button {
        id: closeButton
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        iconText: "󰅖" // md-close
        iconSize: Style.font.body
        horizontalPadding: Style.space(4)
        verticalPadding: Style.space(2)
        tooltipText: "Back to displays (Esc)"
        foreground: root.fg
        fontFamily: root.fontFamily
        onClicked: root.closeRequested()
      }
    }

    PanelSeparator { width: parent.width; foreground: root.fg }
  }

  Flickable {
    id: bodyFlick
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: headerColumn.bottom
    anchors.topMargin: Style.spacing.sm
    anchors.bottom: parent.bottom
    clip: true
    contentWidth: width
    contentHeight: bodyColumn.implicitHeight
    boundsBehavior: Flickable.StopAtBounds
    flickableDirection: Flickable.VerticalFlick

    Column {
      id: bodyColumn
      width: bodyFlick.width
      spacing: Style.spacing.sm

      // --- PINNED SECTION -----------------------------------------------
      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: "PINS (" + root.pinItems.length + ")"
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        font.letterSpacing: 1.2
      }

      Text {
        width: parent.width
        visible: root.pinItems.length === 0
        textFormat: Text.PlainText
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
        lineHeight: 1.35
        text: "No pinned displays. Use the pin icon on a display row to pin it here."
      }

      Repeater {
        model: root.pinItems

        DisplayBox {
          id: pinRow
          width: bodyColumn.width
          bar: root.bar
          title: modelData.name
          subtitle: Model.protocolLabel(modelData.protocol)

          // Explicit properties on the delegate id rather than reaching for
          // modelData inside separately instantiated Component blocks.
          property var entryData: ({
            key: modelData.key,
            name: modelData.name,
            protocol: modelData.protocol
          })

          actions: Component {
            Button {
              iconText: "󰤱" // md-pin_outline: click removes pin
              text: "Unpin"
              iconSize: Style.font.body
              fontSize: Style.font.caption
              horizontalPadding: Style.space(5)
              verticalPadding: Style.space(3)
              tooltipText: "Unpin this display"
              foreground: root.fg
              fontFamily: root.fontFamily
              onClicked: root.unpinRequested(pinRow.entryData)
            }
          }
        }
      }

      // --- HIDDEN SECTION -----------------------------------------------
      Item {
        width: parent.width
        height: Style.spacing.sm
      }

      PanelSeparator {
        width: parent.width
        foreground: root.fg
        strength: 0.12
      }

      Item {
        width: parent.width
        height: Style.space(2)
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: "HIDDEN (" + root.hiddenItems.length + ")"
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        font.letterSpacing: 1.2
      }

      Text {
        width: parent.width
        visible: root.hiddenItems.length === 0
        textFormat: Text.PlainText
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
        lineHeight: 1.35
        text: "Nothing hidden. Use the eye-off icon on a display row to hide it here."
      }

      Repeater {
        model: root.hiddenItems

        DisplayBox {
          id: hiddenRow
          width: bodyColumn.width
          bar: root.bar
          title: modelData.name
          subtitle: Model.protocolLabel(modelData.protocol)

          property var entryData: ({
            key: modelData.key,
            name: modelData.name,
            protocol: modelData.protocol
          })

          actions: Component {
            Button {
              iconText: "󰛐" // md-eye_outline
              text: "Unhide"
              iconSize: Style.font.body
              fontSize: Style.font.caption
              horizontalPadding: Style.space(5)
              verticalPadding: Style.space(3)
              tooltipText: "Show this display again"
              foreground: root.fg
              fontFamily: root.fontFamily
              onClicked: root.unhideRequested(hiddenRow.entryData)
            }
          }
        }
      }

      Button {
        visible: root.hiddenItems.length > 1
        horizontalPadding: Style.space(6)
        verticalPadding: Style.space(3)
        iconText: "󰛐" // md-eye_outline
        text: "Unhide all"
        iconSize: Style.font.body
        fontSize: Style.font.caption
        foreground: root.fg
        fontFamily: root.fontFamily
        anchors.left: parent.left
        onClicked: root.unhideAllRequested()
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
        lineHeight: 1.35
        text: root.hiddenItems.length > 0
          ? "Changes save automatically. Connected or connecting displays stay visible so an active stream is never hidden away."
          : "Changes save automatically."
      }
    }
  }
}
