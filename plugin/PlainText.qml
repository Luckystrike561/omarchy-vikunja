import QtQuick
import qs.Commons
import qs.Commons as Commons

// Every string in this panel comes from Vikunja, so none of it may be read as
// rich text: markup in a task title would otherwise load remote images.
Text {
  textFormat: Text.PlainText
  color: Commons.Color.popups.text
  font.family: Style.font.family
  font.pixelSize: Style.font.body
  elide: Text.ElideRight
}
