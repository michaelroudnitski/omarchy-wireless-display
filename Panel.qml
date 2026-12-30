import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

// Wireless Display bar-widget.
//
// Everything backend-side runs through bin/omarchy-wireless-display-ctl,
// which drives waycast for Miracast and doubletake for AirPlay. This file
// only ever sees that script's {status, errors, pending, connected, peers}
// JSON and never learns which backend answered, so adding the second one
// needed no change here beyond `pending` becoming a list.
//
// The popout, following plugin-mockup.png:
//   1. hero       -- icon, name, what is connected, and a rescan button
//   2. DISPLAYS   -- section label
//   3. one list   -- every display, connected first, each with its own
//                    Extend switch and a pair button
//
// Mode is a property of each row rather than of the panel. It began as one
// Mirror/Extend toggle in the section header, which works only while exactly
// one display can be live: AirPlay fans one capture out to several receivers
// at once, and then a single panel-wide switch can neither describe what each
// of them is doing nor say which one the next change applies to. Putting the
// switch on the row it governs answers both.
//
// An AirPlay row carries a switch only where the daemon answering says it can
// extend. The rule is not about the protocol but about the control: a switch
// that can be thrown and changes nothing is not a consistent list, it is a lie
// about what the row can do. That argument once removed the switch from every
// AirPlay row, when doubletake could only mirror; it now removes it from the
// rows an older daemon is serving, and leaves it on the rest.

Panel {
  id: root
  moduleName: "omarchy-wireless-display"
  ipcTarget: "omarchy-wireless-display"

  // Discovery does not survive the shell. The state file lives in the runtime
  // directory and outlives any one run of the panel, so without this a list
  // found before a restart would be waiting at the next open -- presented as
  // the result of a scan, with nothing to say it describes a network that may
  // be hours old, and suppressing the scan that would correct it. A live
  // session is left alone: that one is still true.
  //
  // --once, because this component is created once per monitor, not once per
  // shell: extending onto a display adds a monitor, and the copy of the widget
  // it brings used to wipe the list the connect had just been made from.
  Component.onCompleted: {
    resetProc.command = [root.ctl, "reset-list", "--once"]
    resetProc.running = true
  }

  // Absolute path to the script shipped alongside this file. Resolved from
  // the component's own URL rather than relying on PATH: the plugin installs
  // to ~/.config/omarchy/plugins/<id>/, which is not on the shell's PATH, so
  // a bare command name simply fails to start. Falls back to the bare name so
  // a PATH install still works.
  readonly property string ctl: {
    var url = Qt.resolvedUrl("bin/omarchy-wireless-display-ctl").toString()
    return url.indexOf("file://") === 0 ? url.substring(7) : "omarchy-wireless-display-ctl"
  }

  readonly property var state: Model.parseState(stateProc.text)

  // Pin and hide preferences. Stored in XDG config rather than inside the
  // plugin's git checkout so hot reloads, shell restarts and plugin updates
  // keep them (and an explicit empty pins list stays unpinned).
  readonly property string prefsPath:
    (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/omarchy/wireless-display-prefs.json"
  property var prefs: Model.defaultPrefs()
  property bool prefsReady: false
  property bool managePrefsOpen: false

  function applyPrefsUpdate(next) {
    prefs = Model.normalizePrefs(next)
    if (prefsReady) prefsFile.setText(JSON.stringify(prefs) + "\n")
  }

  function togglePinFor(item) {
    applyPrefsUpdate(Model.togglePin(prefs, item))
  }

  function setHiddenFor(item, hide) {
    applyPrefsUpdate(Model.setHidden(prefs, item, hide))
  }

  readonly property var displays: Model.displays(state, prefs)

  FileView {
    id: prefsFile
    path: root.prefsPath
    blockLoading: true
    atomicWrites: true
    watchChanges: true
    printErrors: false

    onLoaded: {
      var parsed = Model.parsePrefs(text())
      // Our own atomic setText write echoes onFileChanged; comparing the
      // canonical structures avoids rubber-stamping a fresh `var` object
      // (and rebuilding the row model) on every click.
      if (JSON.stringify(parsed) !== JSON.stringify(root.prefs)) {
        root.prefs = parsed
      }
      root.prefsReady = true
    }
    onLoadFailed: {
      if (!root.prefsReady) {
        root.prefs = Model.defaultPrefs()
        root.prefsReady = true
        Qt.callLater(function() {
          prefsFile.setText(JSON.stringify(root.prefs) + "\n")
        })
      }
    }
    onFileChanged: reload()
  }
  readonly property var missingBackends: Model.missingBackends(state)
  readonly property bool hasConnected: Model.hasConnected(state)
  readonly property bool busy: Model.isBusy(state)
  readonly property bool scanning: state.status === "discovering"
  readonly property string glyphMode: Model.glyphMode(state)

  // Per-display mode, keyed by display id. Mirroring is the default: it is
  // the mode every sink supports, it needs no headless output, and it leaves
  // the desktop exactly as it was -- so the button that is one click away
  // does the smaller thing, and extending, which adds a monitor and starts
  // moving windows onto it, is asked for.
  //
  // Reassigned rather than mutated. QML re-evaluates bindings on a `var`
  // property when the property itself changes, not when the object it holds
  // is edited in place, so `pairModes[id] = mode` would flip nothing on
  // screen. Entries for displays that have gone away are left alone: they
  // cost a string each and mean a display that comes back is remembered.
  property var pairModes: ({})

  function modeFor(displayId) {
    return pairModes[displayId] === "extend" ? "extend" : "mirror"
  }

  function setModeFor(displayId, mode) {
    var next = {}
    for (var key in pairModes) next[key] = pairModes[key]
    next[displayId] = mode
    pairModes = next
  }

  property bool rescanConfirmOpen: false

  // The display whose row is expanded into credential entry, and what has been
  // typed into it. Same shape as the stock network panel's `passwordSsid` /
  // `passwordText`: the row owns the prompt, the panel owns which row.
  //
  // The id is tracked rather than a boolean because the prompt has to survive
  // the two-second state poll rebuilding the list underneath it.
  property string credentialId: ""
  property string credentialText: ""

  // A receiver asking for a PIN opens the prompt by itself. Waiting for the
  // user to notice a changed subtitle and click something would be a worse
  // trade: the code is on the display's screen *now*, and several receivers
  // stop showing it after a while.
  readonly property string credentialWanted: Model.awaitingCredential(state)
  onCredentialWantedChanged: {
    if (credentialWanted !== "") credentialId = credentialWanted
    else if (!credentialProc.running) closeCredentialPrompt()
  }

  // Puts an install line on the clipboard and says so. Nothing is installed
  // from here: a package manager wants a terminal and a password, and a panel
  // that shelled out to one would be doing something the user could not see.
  // Handing them the exact line is the most this can honestly do.
  function copyInstall(pkg) {
    var command = Model.installCommand(pkg)
    copyProc.secret = command
    copyProc.running = true
    // The notification carries no action: it reports what just happened and
    // nothing more, so there is nothing to click and nothing to get wrong.
    Quickshell.execDetached(["omarchy-notification-send", "-g", "󰆏",
      pkg + " install command copied to clipboard", command])
  }

  // Copies every message on show. The text goes over stdin rather than into a
  // shell command line: it is a backend's words, not ours, so quoting it into
  // `bash -c` would be trusting a stranger with the shell -- and an argument
  // is readable by every local user with `ps`. The kit's own copyToClipboard
  // does quote into a shell; this does not need to.
  function copyError() {
    var text = Model.messagesText(root.state)
    if (text === "") return
    copyProc.secret = text
    copyProc.running = true
  }

  function clearErrors() {
    if (clearProc.running) return
    clearProc.command = [root.ctl, "clear-errors"]
    clearProc.running = true
  }

  function closeCredentialPrompt() {
    credentialId = ""
    credentialText = ""
  }

  // Cancelling means ending that connection, not just hiding the field: the
  // receiver is sitting in its own pairing flow waiting for an answer, and
  // leaving it there would keep the panel busy and block every rescan.
  function cancelCredentialPrompt() {
    var id = credentialId
    closeCredentialPrompt()
    if (id !== "") disconnectFrom(id)
  }

  function submitCredential() {
    if (credentialId === "" || credentialText === "" || credentialProc.running) return
    credentialProc.secret = credentialText
    credentialProc.command = [root.ctl, "credential", credentialId]
    credentialProc.running = true
  }

  function pair(displayId) {
    if (!displayId || connectProc.running || root.busy) return
    // The control script turns this into a switch when something else is
    // already connected: it ends that session first, keeping the discovered
    // list, then pairs. Doing it there rather than here avoids issuing a
    // disconnect and a connect from the UI and racing the two.
    connectProc.command = [root.ctl, "connect", displayId, root.modeFor(displayId)]
    connectProc.running = true
  }

  function disconnectFrom(displayId) {
    if (disconnectProc.running) return
    disconnectProc.command = [root.ctl, "disconnect", displayId || ""]
    disconnectProc.running = true
  }

  // Rescanning drops any session, so when one exists the user is asked
  // first. `rescan` in the control script does the teardown and the scan in
  // one call, so there is no window where the panel has disconnected but not
  // yet started looking again.
  function requestRescan() {
    root.managePrefsOpen = false
    if (root.hasConnected) {
      root.rescanConfirmOpen = true
      return
    }
    startRescan()
  }

  function startRescan() {
    root.rescanConfirmOpen = false
    if (scanProc.running) return
    scanProc.command = [root.ctl, "rescan"]
    scanProc.running = true
  }

  // Opening the panel looks for displays, except when one is connected --
  // then it waits for the user, because scanning contends with the session
  // for the radio and would cost them the stream they are watching. Closing
  // ends any discovery session so the radio is not scanning in the
  // background; the cheap state poll below keeps the bar chip live.
  onOpenedChanged: {
    if (opened) {
      // Only an empty panel looks for displays. With a list already on
      // screen, opening does nothing and the list stays exactly as it was --
      // finding them again is what the rescan button is for, and doing it
      // unasked would move the rows under a pointer already heading for one.
      //
      // A connected display counts as a list: it is in `displays`, so this
      // returns before scanning and the session survives being looked at.
      if (root.displays.length > 0) return
      scanProc.command = [root.ctl, "scan-start"]
    } else {
      root.rescanConfirmOpen = false
      root.managePrefsOpen = false
      root.closeCredentialPrompt()
      scanProc.command = [root.ctl, "scan-stop"]
    }
    scanProc.running = true
  }

  // The root takes its size from the button, which is what gives the widget a
  // footprint in the bar. Without this the root Item is zero-sized, the button
  // dutifully fills that nothing, and the widget is present and working but
  // completely invisible.
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // The mark is drawn rather than typed -- a cast icon whose waves change
  // with the state -- so it goes in through the button's iconComponent slot,
  // which puts it in the same optical canvas a plain glyph would get.
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    iconComponent: Component {
      WirelessGlyph {
        mode: root.glyphMode
        color: button.foreground
        fontFamily: button.fontFamily
        fontSize: button.fontSize
      }
    }
    onPressed: function(b) { root.toggle() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(
      root.managePrefsOpen
        ? Math.max(panelBody.implicitHeight, Style.space(440))
        : panelBody.implicitHeight,
      Style.space(560))

    // An Item rather than the Column directly, so the confirmation can
    // overlay the content instead of being laid out as another row in it.
    Item {
      id: panelBody
      width: parent.width
      height: parent.height
      implicitHeight: panelColumn.implicitHeight

      Column {
        id: panelColumn
        width: parent.width
        spacing: Style.spacing.md

        // --- row 1: what this is, what it is doing, and a way to look again
        PanelHero {
          id: hero
          // PanelHero reserves a hero-icon slot even with no iconComponent.
          // Offset the whole hero by that empty inset while preserving its
          // right edge, so the title aligns with the content below.
          x: -Style.heroTitleInset(0)
          width: parent.width + Style.heroTitleInset(0)
          title: "Cast"
          meta: Model.headerSubtitle(root.state)
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily

          // Inert while a scan runs, and still. It used to pulse, beside a
          // status mark that animates the same scan and rows that pulse while
          // pairing -- too much moving at once for one piece of news, and the
          // mark alone says it. Dimmed rather than left looking pressable.
          trailingControl: Component {
            Button {
              tooltipText: root.hasConnected
                ? "Scan again (disconnects the current display)"
                : "Scan for displays"
              iconText: "󰑓"
              iconSize: Style.font.icon
              enabled: !root.scanning
              foreground: enabled ? hero.foreground : Qt.darker(hero.foreground, 1.4)
              fontFamily: hero.fontFamily
              onClicked: root.requestRescan()
            }
          }
        }

        // Errors get their own lines: they can be far longer than the hero's
        // subtitle, which elides rather than wraps.
        //
        // Shown whenever there are any, whatever else is happening. This used
        // to key on `status`, which ranks an error below every live session,
        // so a connect that failed while another display streamed never
        // showed at all -- exactly when it most needed seeing. They stay
        // until the user dismisses them, rescans, or starts another connect;
        // nothing in the background takes them away.
        //
        // The notice, when there is one, sits under them dimmed: it is worth
        // knowing and dismisses the same way, but nothing has failed.
        Item {
          width: parent.width
          visible: root.state.errors.length > 0 || root.state.notice !== ""
          implicitHeight: visible ? Math.max(messageColumn.implicitHeight, messageButtons.implicitHeight) : 0

          Column {
            id: messageColumn
            anchors.left: parent.left
            anchors.right: messageButtons.left
            anchors.rightMargin: Style.spacing.controlGap
            anchors.top: parent.top
            spacing: Style.spacing.sm

            Repeater {
              model: Model.errorLines(root.state)

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: modelData
                color: Color.urgent
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }
            }

            Text {
              width: parent.width
              visible: root.state.notice !== ""
              textFormat: Text.PlainText
              text: root.state.notice
              color: Qt.darker(root.bar.foreground, 1.4)
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          // Backend messages are long, exact, and the thing a bug report needs
          // verbatim -- "configure PTP media clock: SETUP response omitted
          // timingPeerInfo.ClockID" is not something anyone retypes. The panel
          // has no selectable text, so without this the only way to move one
          // out of here is a photograph of the screen.
          //
          // Anchored to the top rather than centred: the messages wrap, and
          // buttons that drift down the further they wrap read as unrelated
          // to the lines they belong to.
          Row {
            id: messageButtons
            anchors.right: parent.right
            anchors.rightMargin: Style.spacing.sm
            anchors.top: parent.top
            spacing: Style.spacing.controlGap

            Button {
              iconText: "󰆏"
              iconSize: Style.font.icon
              tooltipText: root.state.errors.length + (root.state.notice !== "" ? 1 : 0) > 1
                ? "Copy these messages"
                : "Copy this message"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              onClicked: root.copyError()
            }

            // U+F0156, md-close. Not 󰅙, the close-circle on a connected row:
            // that one ends a session, and this must not look as if it might.
            Button {
              iconText: "󰅖"
              iconSize: Style.font.icon
              tooltipText: "Dismiss"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              onClicked: root.clearErrors()
            }
          }
        }

        PanelSeparator { width: parent.width; foreground: root.bar.foreground }

        // --- row 2: the list's label --------------------------------------
        //
        // Deliberately not PanelSectionHeader: this has to match the hero's
        // subtitle exactly, and that is PanelHero's own meta text --
        // uppercased, caption size, bold, letter-spaced, dimmed. The section
        // header uses the same size and weight but neither uppercases nor
        // letter-spaces, so the two would not sit together.
        Item {
          id: displaysHeaderRow
          width: parent.width
          height: Math.max(displaysLabel.implicitHeight, managePrefsButton.implicitHeight)

          Text {
            id: displaysLabel
            anchors.left: parent.left
            anchors.right: managePrefsButton.left
            anchors.rightMargin: Style.spacing.sm
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: "Displays".toUpperCase()
            color: Qt.darker(root.bar.foreground, 1.4)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 1.2
          }

          Button {
            id: managePrefsButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: root.prefs.hidden.length > 0
              ? "Pins & hidden (" + root.prefs.hidden.length + ")"
              : "Pins & hidden"
            fontSize: Style.font.caption
            fontFamily: root.bar.fontFamily
            horizontalPadding: Style.space(2)
            verticalPadding: Style.space(2)
            tooltipText: "Manage pinned and hidden displays"
            foreground: root.bar.foreground
            onClicked: {
              root.rescanConfirmOpen = false
              root.managePrefsOpen = true
            }
          }
        }

        // --- row 3: every display, connected first ------------------------
        Column {
          width: parent.width
          spacing: Style.spacing.sm
          visible: root.displays.length > 0

          Repeater {
            model: root.displays

            DisplayBox {
              id: displayRow
              width: parent.width
              bar: root.bar
              title: modelData.name
              subtitle: Model.displaySubtitle(modelData)
              highlighted: modelData.connected

              // Carried across explicitly rather than reaching for
              // `modelData` inside the Component: the delegate's model
              // context is not something a separately-instantiated Component
              // should be relied on to see.
              property string displayId: modelData.id
              property bool isConnected: modelData.connected
              property bool isPending: modelData.pending
              property bool isPinned: modelData.pinned
              property var targetItem: ({
                key: modelData.key,
                id: modelData.id,
                name: modelData.name,
                protocol: modelData.protocol
              })

              // Whether this display's mode is a choice at all. Miracast
              // always is; an AirPlay row is only where the running daemon
              // advertises extend, so older ones carry no switch.
              property bool modal: Model.supportsExtend(modelData.protocol, root.state)

              // A live display shows the mode it actually negotiated, which
              // is not necessarily the one the switch was left on; everything
              // else shows what the next pairing will ask for.
              property bool live: modelData.connected || modelData.pending
              property string mode: live && modelData.mode
                ? modelData.mode
                : root.modeFor(modelData.id)

              // Which credential this receiver asked for, "" once it has been
              // answered. Kept separate from `expanded`: the field stays up
              // while the answer is in flight, and this has already gone back
              // to "" by then.
              property string awaiting: modelData.awaiting
              expanded: root.credentialId === modelData.id

              leadingAction: Component {
                Button {
                  id: pairButton
                  visible: !displayRow.isConnected
                  tooltipText: displayRow.isPending ? "Connecting…"
                    : (displayRow.mode === "extend"
                      ? "Pair, extending onto this display"
                      : "Pair, mirroring onto this display")
                  iconText: "\u{F0118}" // md-cast (outline)
                  iconSize: Style.font.icon
                  enabled: !root.busy
                  foreground: enabled ? root.bar.foreground : Qt.darker(root.bar.foreground, 1.4)
                  fontFamily: root.bar.fontFamily
                  onClicked: root.pair(displayRow.displayId)
                }
              }

              actions: Component {
                Row {
                  spacing: Style.spacing.controlGap

                  // One compact, labeled control replaces the switch plus
                  // its separate EXTEND label. A tap switches modes; live
                  // sessions are read-only because changing mode requires a
                  // disconnect and a new pairing.
                  // Compact, fixed-size action targets keep the row calm and
                  // make the action order consistent across every display.
                  Button {
                    id: pinButton
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(32)
                    height: width
                    horizontalPadding: 0
                    verticalPadding: 0
                    iconText: displayRow.isPinned ? "󰐃" : "󰤱"
                    iconSize: Style.font.icon
                    selected: displayRow.isPinned
                    accent: Commons.Color.accent
                    tooltipText: displayRow.isPinned
                      ? "Unpin display"
                      : "Pin display to the top"
                    foreground: root.bar.foreground
                    fontFamily: root.bar.fontFamily
                    onClicked: root.togglePinFor(displayRow.targetItem)
                  }

                  Button {
                    id: modeChip
                    visible: displayRow.modal
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(32)
                    height: width
                    horizontalPadding: 0
                    verticalPadding: 0
                    iconText: displayRow.mode === "extend" ? "\u{F037A}" : "\u{F0379}"
                    iconSize: Style.font.icon
                    tooltipText: displayRow.live
                      ? (displayRow.mode === "extend" ? "Extend mode (connected)" : "Mirror mode (connected)")
                      : "Switch to " + (displayRow.mode === "extend" ? "mirroring" : "extending")
                    enabled: !displayRow.live
                    fontFamily: root.bar.fontFamily
                    foreground: enabled ? root.bar.foreground : Qt.darker(root.bar.foreground, 1.4)
                    onClicked: root.setModeFor(displayRow.displayId,
                      displayRow.mode === "extend" ? "mirror" : "extend")
                  }

                  Button {
                    id: hideButton
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(32)
                    height: width
                    horizontalPadding: 0
                    verticalPadding: 0
                    iconText: "󰛑" // md-eye_off_outline
                    iconSize: Style.font.icon
                    enabled: !displayRow.live
                    tooltipText: displayRow.live
                      ? "Disconnect first to hide this display"
                      : "Hide display"
                    foreground: enabled
                      ? Qt.darker(root.bar.foreground, 1.15)
                      : Qt.darker(root.bar.foreground, 2.4)
                    fontFamily: root.bar.fontFamily
                    onClicked: root.setHiddenFor(displayRow.targetItem, true)
                  }

                  // U+F0159, md-close-circle -- the same mark the stock
                  // Bluetooth panel puts on "forget".
                  //
                  // Sized off the pair button rather than off its own glyph:
                  // only one of the two is ever visible, and taking the
                  // other's width keeps the row's right edge in the same
                  // place as a display connects and disconnects, whatever the
                  // two glyphs' advances turn out to be.
                  Button {
                    id: disconnectButton
                    visible: displayRow.isConnected
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(32)
                    height: width
                    horizontalPadding: 0
                    verticalPadding: 0
                    iconText: "󰅙"
                    iconSize: Style.font.icon
                    tooltipText: "Disconnect"
                    foreground: root.bar.foreground
                    fontFamily: root.bar.fontFamily
                    onClicked: root.disconnectFrom(displayRow.displayId)
                  }
                }
              }

              // The credential prompt, revealed inside this row rather than
              // over the panel, so which display is being asked about is never
              // in doubt. Deliberately the same arrangement the stock network
              // panel uses for a Wi-Fi passphrase: a masked field with the
              // submit button on its trailing edge, Enter to send, Escape to
              // give up.
              expansion: Component {
                Item {
                  implicitHeight: credentialField.implicitHeight + hint.implicitHeight + Style.space(4)

                  TextField {
                    id: credentialField
                    anchors.left: parent.left
                    anchors.right: submitButton.left
                    anchors.rightMargin: Style.space(6)
                    anchors.top: parent.top
                    password: true
                    placeholderText: Model.credentialLabel(displayRow.awaiting)
                    enabled: !credentialProc.running
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.body
                    foreground: root.bar.foreground
                    horizontalPadding: Style.spacing.controlGap
                    verticalPadding: Style.spacing.controlPaddingY
                    text: root.credentialText

                    onAccepted: root.submitCredential()
                    onTextChanged: if (text !== root.credentialText) root.credentialText = text
                    Keys.onEscapePressed: root.cancelCredentialPrompt()

                    // Qt.callLater, not a direct call: the Loader is still
                    // building this item when Component.onCompleted runs, and
                    // focus handed to an item that is not in the scene yet
                    // goes nowhere.
                    Component.onCompleted: Qt.callLater(forceActiveFocus)
                  }

                  PanelActionButton {
                    id: submitButton
                    anchors.right: parent.right
                    anchors.verticalCenter: credentialField.verticalCenter
                    enabled: root.credentialText !== "" && !credentialProc.running
                    iconText: "󰄬"
                    tooltipText: "Send"
                    foreground: root.bar.foreground
                    fontFamily: root.bar.fontFamily
                    onClicked: root.submitCredential()
                  }

                  Text {
                    id: hint
                    textFormat: Text.PlainText
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: credentialField.bottom
                    anchors.topMargin: Style.space(4)
                    text: credentialProc.running
                      ? "Sending…"
                      : Model.credentialHint(displayRow.awaiting)
                    color: Qt.darker(root.bar.foreground, 1.4)
                    font.family: root.bar.fontFamily
                    font.pixelSize: Style.font.caption
                    wrapMode: Text.WordWrap
                  }
                }
              }
            }
          }
        }

        // --- a backend that is not installed ------------------------------
        //
        // Below the list rather than on the error line: nothing has failed,
        // and a permanent note in red would both cry wolf and squat on the
        // one line real failures have to appear in. One row per protocol,
        // dimmed, present only while the binary is absent -- presence is
        // re-read on every poll, so installing the package makes the row go
        // away without a restart.
        Column {
          width: parent.width
          spacing: Style.spacing.sm
          visible: root.missingBackends.length > 0

          Repeater {
            model: root.missingBackends

            Item {
              id: missingRow
              width: parent.width
              implicitHeight: Math.max(missingText.implicitHeight, copyInstallButton.implicitHeight)

              property string pkg: modelData.pkg

              Text {
                id: missingText
                textFormat: Text.PlainText
                anchors.left: parent.left
                anchors.right: copyInstallButton.left
                anchors.rightMargin: Style.spacing.controlGap
                anchors.verticalCenter: parent.verticalCenter
                text: Model.missingBackendText(modelData)
                color: Qt.darker(root.bar.foreground, 1.4)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }

              // The whole row is the target, not just the glyph: the sentence
              // is what the eye lands on, and a line that explains what to
              // install should be the thing that hands you the command.
              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.copyInstall(missingRow.pkg)

                PanelToolTip {
                  visible: parent.containsMouse
                  text: Model.installCommand(missingRow.pkg)
                  fontFamily: root.bar.fontFamily
                }
              }

              Button {
                id: copyInstallButton
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.sm
                anchors.verticalCenter: parent.verticalCenter
                iconText: "󰆏"
                iconSize: Style.font.icon
                tooltipText: Model.installCommand(missingRow.pkg)
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                onClicked: root.copyInstall(missingRow.pkg)
              }
            }
          }
        }

      }

      Loader {
        id: prefsOverlayLoader
        width: parent.width
        height: parent.height
        anchors.left: parent.left
        anchors.top: parent.top
        z: 5
        active: root.managePrefsOpen
        visible: root.managePrefsOpen

        sourceComponent: Component {
          Item {
            anchors.fill: parent

            PrefsMenu {
              anchors.fill: parent
              bar: root.bar
              pinItems: root.prefs.pins
              hiddenItems: root.prefs.hidden
              onCloseRequested: root.managePrefsOpen = false
              onUnpinRequested: function(item) { root.togglePinFor(item) }
              // Unpin in PrefsMenu emits unpinRequested with the record;
              // Model.togglePin toggles by exact key so it only removes.
              onUnhideRequested: function(item) { root.setHiddenFor(item, false) }
              onUnhideAllRequested: root.applyPrefsUpdate(Model.clearHidden(root.prefs))
            }
          }
        }
      }

      ConfirmDialog {
        anchors.fill: parent
        z: 10
        opened: root.rescanConfirmOpen
        message: root.state.connected.length === 1
          ? "Scanning again will disconnect " + Model.peerLabel(root.state.connected[0]) + "."
          : "Scanning again will disconnect the connected displays."
        // ConfirmDialog's buttons are a fixed Style.space(88) wide with the
        // label centred and no eliding, so a longer phrase overflows rather
        // than shrinking the text or growing the button. Keep them short.
        confirmText: "Proceed"
        cancelText: "Cancel"
        foreground: root.bar.foreground
        fontFamily: root.bar.fontFamily
        onCanceled: root.rescanConfirmOpen = false
        onConfirmed: root.startRescan()
      }
    }
  }

  // --- backend processes ------------------------------------------------

  // Lightweight, always running while this widget is mounted so the chip
  // icon reflects connection state even with the popup closed.
  //
  // StdioCollector, not SplitParser: `ctl state` emits pretty-printed JSON
  // spanning many lines, and SplitParser hands over one line at a time — so
  // `text` held just the final "}", JSON.parse threw, and parseState fell
  // back to its empty default. Collect the whole stream and parse once.
  Process {
    id: stateProc
    command: [root.ctl, "state"]
    property string text: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: stateProc.text = text
    }
  }

  Timer {
    interval: 2000
    running: true
    repeat: true
    // Deliberately not triggeredOnStart. That fired the first poll in the same
    // instant the mount fired `reset-list`, and the poll usually won: the
    // panel's first painted state was the one from before the reset, so a
    // list left over from the last run of the shell appeared on screen and
    // stayed there -- the reset finishing does not re-poll, because setting
    // `running = true` on a Process that is already running does nothing, so
    // nothing corrected it until this timer came round two seconds later.
    //
    // The first poll is now the one `reset-list` asks for when it finishes,
    // and this timer is the fallback if that never happens.
    onTriggered: if (!stateProc.running) stateProc.running = true
  }

  // The code goes over stdin, never argv -- an argument is readable by every
  // local user with `ps`, and the control script hands it straight to
  // doubletake's socket for the same reason. This is the stock network
  // panel's enterprise-passphrase idiom.
  Process {
    id: credentialProc
    property string secret: ""
    stdinEnabled: true
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    onRunningChanged: {
      if (running) return
      // Whether it was accepted is not this process's answer to give: the
      // receiver decides, and the next state poll carries the verdict. Clear
      // the typed value either way so a wrong code is not left on screen.
      root.credentialText = ""
      if (root.credentialWanted === "") root.closeCredentialPrompt()
      stateProc.running = true
    }
  }

  Process {
    id: copyProc
    command: ["wl-copy"]
    property string secret: ""
    stdinEnabled: true
    onStarted: {
      write(secret)
      secret = ""
      stdinEnabled = false
    }
  }

  // Owns the first poll of the session: nothing should be drawn from a state
  // this has not yet cleared.
  Process { id: resetProc; onRunningChanged: if (!running) stateProc.running = true }
  Process { id: scanProc; onRunningChanged: if (!running) stateProc.running = true }
  Process { id: connectProc; onRunningChanged: if (!running) stateProc.running = true }
  Process { id: disconnectProc; onRunningChanged: if (!running) stateProc.running = true }
  Process { id: clearProc; onRunningChanged: if (!running) stateProc.running = true }
}
