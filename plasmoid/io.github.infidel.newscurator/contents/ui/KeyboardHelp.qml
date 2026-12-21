import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3

// The key list in its own dialog window, opened from the ! button in Settings or with F1.
Window {
    id: help

    title: i18n("Keyboard Shortcuts")
    flags: Qt.Dialog
    // Not tied to the panel: a dialog of the popup would stay above every window.
    transientParent: null
    color: Kirigami.Theme.backgroundColor
    width: Kirigami.Units.gridUnit * 24
    height: Math.min(Kirigami.Units.gridUnit * 30, column.implicitHeight + Kirigami.Units.gridUnit * 2)
    minimumWidth: Kirigami.Units.gridUnit * 18
    minimumHeight: Kirigami.Units.gridUnit * 12

    // One row per key. A new key goes here, in its handler and in the README table.
    readonly property var keys: [
        [i18n("Up, Down or K, J"), i18n("move in the list")],
        [i18n("Enter"), i18n("open the article")],
        [i18n("Right, Left or J, K"), i18n("next or previous article, in the reader")],
        [i18n("Space, Shift+Space"), i18n("scroll a page, in the reader")],
        [i18n("+ and -"), i18n("text size, in the reader")],
        [i18n("S"), i18n("star")],
        [i18n("M"), i18n("mark read or unread, in the list")],
        [i18n("B"), i18n("open in the browser")],
        [i18n("/ or Ctrl+F"), i18n("search")],
        [i18n("R or F5"), i18n("refresh")],
        [i18n("Shift+A"), i18n("mark everything here read")],
        [i18n("Ctrl+Z"), i18n("undo it, while the notice shows")],
        [i18n("Ctrl+N"), i18n("add a feed")],
        [i18n("Ctrl+,"), i18n("settings")],
        [i18n("F1"), i18n("this list")],
        [i18n("Esc"), i18n("go back or close")]
    ]

    Shortcut {
        sequences: [StandardKey.Close, "Esc"]
        onActivated: help.close()
    }

    ColumnLayout {
        id: column
        anchors.fill: parent
        anchors.margins: Kirigami.Units.gridUnit
        spacing: Kirigami.Units.largeSpacing

        Kirigami.Heading {
            level: 2
            text: help.title
            Accessible.role: Accessible.Heading
        }

        ScrollView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentWidth: availableWidth
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            GridLayout {
                width: parent.width
                columns: 2
                columnSpacing: Kirigami.Units.largeSpacing
                rowSpacing: Kirigami.Units.smallSpacing
                Repeater {
                    model: help.keys.length * 2
                    delegate: PlasmaComponents3.Label {
                        required property int index
                        readonly property bool isKey: index % 2 === 0
                        Layout.fillWidth: !isKey
                        Layout.alignment: Qt.AlignTop
                        text: help.keys[Math.floor(index / 2)][isKey ? 0 : 1]
                        font.weight: isKey ? Font.DemiBold : Font.Normal
                        opacity: isKey ? 1 : 0.75
                        wrapMode: Text.WordWrap
                    }
                }
            }
        }

        PlasmaComponents3.Button {
            Layout.alignment: Qt.AlignRight
            text: i18n("Close")
            icon.name: "window-close"
            onClicked: help.close()
        }
    }
}
