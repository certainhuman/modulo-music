package com.modulomusic.modulo

import com.ryanheise.audioservice.AudioServiceActivity

// AudioServiceActivity shares its Flutter engine with the playback service,
// so the Dart side, and with it the music, keeps running when this activity
// goes to the background or is closed.
class MainActivity : AudioServiceActivity()
