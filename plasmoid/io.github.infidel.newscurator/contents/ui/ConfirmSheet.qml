import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3

// Small modal confirmation. Used before sweeps that touch a lot of state at once, so the
// destructive action is a deliberate second decision instead of a double click.
Item {
    id: sheet

    property string title: ""
    property string message: ""
    property string detail: ""
    property string confirmLabel: ""
    property string confirmIcon: "dialog-ok-apply"

    Accessible.role: Accessible.Dialog
    Accessible.name: sheet.title
    onVisibleChanged: if (visible) confirmButton.forceActiveFocus()

    signal confirmed()
    signal cancelled()

    Rectangle {
        anchors.fill: parent
        color: "black"
        opacity: 0.3
        MouseArea {
            anchors.fill: parent
            onClicked: sheet.cancelled()
        }
    }

    // A KDE prompt dialog: icon beside the title and message, buttons at the bottom right with
    // the affirmative one first.
    Kirigami.ShadowedRectangle {
        anchors.centerIn: parent
        width: Math.min(parent.width - Kirigami.Units.gridUnit * 2, Kirigami.Units.gridUnit * 20)
        height: body.implicitHeight + Kirigami.Units.largeSpacing * 4
        radius: Kirigami.Units.cornerRadius
        color: Kirigami.Theme.backgroundColor
        border.width: 1
        border.color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                              Kirigami.Theme.textColor.b, 0.2)
        shadow.size: Kirigami.Units.gridUnit
        shadow.yOffset: 2
        shadow.color: Qt.rgba(0, 0, 0, 0.25)

        ColumnLayout {
            id: body
            anchors.fill: parent
            anchors.margins: Kirigami.Units.largeSpacing * 2
            spacing: Kirigami.Units.largeSpacing

            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.largeSpacing
                Kirigami.Icon {
                    Layout.alignment: Qt.AlignTop
                    source: sheet.confirmIcon
                    implicitWidth: Kirigami.Units.iconSizes.medium
                    implicitHeight: implicitWidth
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing
                    Kirigami.Heading {
                        Layout.fillWidth: true
                        level: 3
                        text: sheet.title
                        wrapMode: Text.WordWrap
                    }
                    PlasmaComponents3.Label {
                        Layout.fillWidth: true
                        text: sheet.message
                        wrapMode: Text.WordWrap
                    }
                    PlasmaComponents3.Label {
                        Layout.fillWidth: true
                        visible: sheet.detail.length > 0
                        text: sheet.detail
                        opacity: 0.7
                        wrapMode: Text.WordWrap
                    }
                }
            }

            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: Kirigami.Units.smallSpacing
                PlasmaComponents3.Button {
                    id: confirmButton
                    text: sheet.confirmLabel
                    icon.name: sheet.confirmIcon
                    onClicked: sheet.confirmed()
                }
                PlasmaComponents3.Button {
                    text: i18n("Cancel")
                    icon.name: "dialog-cancel"
                    onClicked: sheet.cancelled()
                }
            }
        }
    }
}
