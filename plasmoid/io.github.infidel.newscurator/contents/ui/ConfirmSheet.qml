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

    // Derived like the list accent, so a pale theme highlight still reads as a button colour.
    readonly property color accent: {
        var c = Kirigami.Theme.highlightColor
        var f = Kirigami.Theme.textColor
        var light = (0.2126 * f.r + 0.7152 * f.g + 0.0722 * f.b) < 0.5
        return light ? Qt.darker(c, 1.9) : Qt.lighter(c, 1.55)
    }

    Rectangle {
        anchors.fill: parent
        color: "black"
        opacity: 0.3
        MouseArea {
            anchors.fill: parent
            onClicked: sheet.cancelled()
        }
    }

    // An alert as on macOS: icon, centred title and message, two equal buttons below.
    Kirigami.ShadowedRectangle {
        anchors.centerIn: parent
        width: Math.min(parent.width - Kirigami.Units.gridUnit * 2, Kirigami.Units.gridUnit * 17)
        height: body.implicitHeight + Kirigami.Units.gridUnit * 2
        radius: Kirigami.Units.smallSpacing * 3
        color: Kirigami.Theme.backgroundColor
        shadow.size: Kirigami.Units.gridUnit * 1.5
        shadow.yOffset: 4
        shadow.color: Qt.rgba(0, 0, 0, 0.3)

        ColumnLayout {
            id: body
            anchors.fill: parent
            anchors.margins: Kirigami.Units.gridUnit
            spacing: Kirigami.Units.smallSpacing * 1.5

            Kirigami.Icon {
                Layout.alignment: Qt.AlignHCenter
                source: sheet.confirmIcon
                implicitWidth: Kirigami.Units.iconSizes.large
                implicitHeight: implicitWidth
            }
            Text {
                Layout.fillWidth: true
                text: sheet.title
                color: Kirigami.Theme.textColor
                font.weight: Font.Bold
                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.85)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
            Text {
                Layout.fillWidth: true
                text: sheet.message
                color: Kirigami.Theme.textColor
                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.72)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
            Text {
                Layout.fillWidth: true
                visible: sheet.detail.length > 0
                text: sheet.detail
                color: Kirigami.Theme.disabledTextColor
                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.66)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Kirigami.Units.smallSpacing
                spacing: Kirigami.Units.smallSpacing
                uniformCellSizes: true
                PlasmaComponents3.Button {
                    Layout.fillWidth: true
                    text: i18n("Cancel")
                    onClicked: sheet.cancelled()
                }
                PlasmaComponents3.Button {
                    id: confirmButton
                    Layout.fillWidth: true
                    text: sheet.confirmLabel
                    onClicked: sheet.confirmed()
                    contentItem: Text {
                        text: confirmButton.text
                        color: sheet.accent
                        font.weight: Font.DemiBold
                        font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }
}
