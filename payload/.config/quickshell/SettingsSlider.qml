import QtQuick
import QtQuick.Controls

Slider {
    id: slider
    width: parent.width; height: 34; from: 0; to: 100; stepSize: 1
    leftPadding: 10; rightPadding: 10
    background: Rectangle {
        x: slider.leftPadding; width: slider.availableWidth
        y: (slider.height-height)/2; height: 7; radius: 4
        color: Qt.alpha(Theme.fg,0.12)
        Rectangle { width: parent.width*slider.visualPosition; height: parent.height; radius: 4; color: Theme.accent }
    }
    handle: Rectangle {
        width: 20; height: 20; radius: 10
        x: slider.leftPadding+slider.visualPosition*slider.availableWidth-width/2
        y: (slider.height-height)/2
        color: Theme.accent; border.width: 3; border.color: Theme.cardSolid
        scale: slider.pressed || slider.visualFocus ? 1.22 : 1
        Behavior on scale { NumberAnimation { duration: 110 } }
    }
}
