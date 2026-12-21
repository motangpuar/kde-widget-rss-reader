import QtQuick
import org.kde.kirigami as Kirigami

// The widget in a normal window. It belongs to the applet instance, so it needs no second process,
// no handover and no probe.
Window {
    id: window

    required property var applet

    title: applet.readerOpen && applet.article ? applet.article.title : i18n("News Curator")
    color: Kirigami.Theme.backgroundColor
    minimumWidth: Kirigami.Units.gridUnit * 24
    minimumHeight: Kirigami.Units.gridUnit * 16
    // Without this Qt ties the window to the panel: always on top of it, and no task bar entry.
    transientParent: null

    onClosing: applet.closeWindow()

    Shortcut {
        sequences: [StandardKey.Close]
        onActivated: window.close()
    }

    MainView {
        anchors.fill: parent
        focus: true
        applet: window.applet
        windowed: true
    }
}
