// Attributes for the text inputs below that stop phone keyboards from
// "helping": capitalising the first letter, auto-correcting, or adding a
// trailing space. Any of those silently turns a correct SSID/password into
// a wrong one, which is a classic cause of "it just won't connect".
#define NO_AUTOCORRECT "autocapitalize=\"off\" autocorrect=\"off\" autocomplete=\"off\" spellcheck=\"false\""

// Escapes text for safe use inside a double-quoted HTML attribute. Without
// this, an SSID or password containing a quote, ampersand or angle bracket
// breaks the form field: it gets cut off in the page, and saving the form
// then stores the truncated value.
String htmlEscape(const char *text) {
  String out;
  out.reserve(strlen(text) + 8);
  for (const char *p = text; *p; p++) {
    switch (*p) {
      case '&':  out += "&amp;";  break;
      case '<':  out += "&lt;";   break;
      case '>':  out += "&gt;";   break;
      case '"':  out += "&quot;"; break;
      case '\'': out += "&#39;";  break;
      default:   out += *p;       break;
    }
  }
  return out;
}

// Cleans up a string just read back from EEPROM. On a chip that has never
// had a value saved, flash reads back as 0xFF bytes with no terminator, so
// force-terminate the buffer and treat a leading 0xFF as "empty". Otherwise
// the garbage ends up in the form fields, and typing into one without
// clearing it first saves "garbage + what you typed".
void sanitizeStoredString(char *buffer, size_t size) {
  buffer[size - 1] = '\0';
  if ((uint8_t)buffer[0] == 0xFF) buffer[0] = '\0';
}

void handleRoot() {
  if (server.method() == HTTP_POST) {
    tft.fillScreen(GC9A01A_BLACK);
    for (uint16_t degrees = 0; degrees < 360; degrees += 10) {
      float angle = 2.0 * pi / 360 * degrees;
      int x = clock_center_x + (SCREEN_DIAMETER / 2 - 50) * sin(angle);
      int y = clock_center_y - (SCREEN_DIAMETER / 2 - 50) * cos(angle);
      tft.fillCircle(x, y, 10, GC9A01A_YELLOW);
      delay(50);
    }
    delay(500);

    snprintf(ssid, sizeof(ssid), "%s", server.arg("ssid").c_str());
    snprintf(wifiPassword, sizeof(wifiPassword), "%s", server.arg("password").c_str());
    snprintf(owmApiKey, sizeof(owmApiKey), "%s", server.arg("owmApiKey").c_str());
    snprintf(owmLat, sizeof(owmLat), "%s", server.arg("owmLat").c_str());
    snprintf(owmLon, sizeof(owmLon), "%s", server.arg("owmLon").c_str());

    // Store values in EEProm. Always write the password (even if blank) -
    // an open network genuinely has no password, and skipping the write
    // here used to leave stale/garbage EEPROM bytes behind instead of an
    // empty string, which broke connecting to open APs.
    EEPROM.put(SSID_ADDR, ssid);
    EEPROM.put(WIFI_PASSWORD_ADDR, wifiPassword);
    EEPROM.put(OWM_API_KEY_ADDR, owmApiKey);
    EEPROM.put(OWM_LAT_ADDR, owmLat);
    EEPROM.put(OWM_LON_ADDR, owmLon);
    EEPROM.commit();

    delay(500);
    ESP.restart();
  }

  // Read back to check if the values are stored correctly
  EEPROM.get(SSID_ADDR, ssid);
  EEPROM.get(WIFI_PASSWORD_ADDR, wifiPassword);
  EEPROM.get(OWM_API_KEY_ADDR, owmApiKey);
  EEPROM.get(OWM_LAT_ADDR, owmLat);
  EEPROM.get(OWM_LON_ADDR, owmLon);

  // Same freshly-erased-flash handling as setup() - these get printed
  // straight into the HTML below, so a stray 0xFF byte would otherwise
  // show up as a literal garbage character in the form fields. This
  // includes the SSID and password: the re-read above overwrites the
  // cleaned-up copies setup() made, so they need cleaning again here.
  sanitizeStoredString(ssid, sizeof(ssid));
  sanitizeStoredString(wifiPassword, sizeof(wifiPassword));
  sanitizeStoredString(owmApiKey, sizeof(owmApiKey));
  sanitizeStoredString(owmLat, sizeof(owmLat));
  sanitizeStoredString(owmLon, sizeof(owmLon));

  String rootForm = String(CSS) + "<html>\
  <body>\
    <div class=\"container\">\
      <h1>Settings</h1>\
      <form method=\"POST\" action=\"/\">\
        SSID (2.4GHz network):</br>\
        <input type=\"text\" name=\"ssid\" " NO_AUTOCORRECT " value=\""
                    + htmlEscape(ssid) + "\"></br></br>\
        Password:</br>\
        <input type=\"text\" name=\"password\" " NO_AUTOCORRECT " value=\""
                    + htmlEscape(wifiPassword) + "\"></br></br>\
        OpenWeatherMap API key:</br>\
        <input type=\"text\" name=\"owmApiKey\" " NO_AUTOCORRECT " value=\""
                    + htmlEscape(owmApiKey) + "\"></br></br>\
        Latitude:</br>\
        <input type=\"text\" name=\"owmLat\" " NO_AUTOCORRECT " value=\""
                    + htmlEscape(owmLat) + "\"></br></br>\
        Longitude:</br>\
        <input type=\"text\" name=\"owmLon\" " NO_AUTOCORRECT " value=\""
                    + htmlEscape(owmLon) + "\">\
        <input type=\"submit\" value=\"Submit\">\
      </form>\
    </div>\
  </body>\
</html>";

  server.send(200, "text/html", rootForm);
}
