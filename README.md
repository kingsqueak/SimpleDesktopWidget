# SimpleDesktopWidget

A desktop widget for macOS: a big, bold clock, a three-day forecast and today's calendar events, floating on the desktop on a soft drop shadow. It sits just above the desktop icons and below every window, on all Spaces.

![SimpleDesktopWidget on a desktop: clock, Zulu time, a thunderstorm watch, three-day forecast, nearby lightning, a Tempest station and today's events](packaging/screenshot/screenshot.png)

<sub>Sample data: the town, forecast, alert, lightning, station readings and events in the screenshot are made up.</sub>

- **Clock:** 12 or 24-hour, optional seconds, the date, and Zulu (UTC) time in 24-hour format.
- **Forecast:** three days from [Open-Meteo](https://open-meteo.com) (free, no key, worldwide): icon, high/low with a temperature bar, rain amount and chance, wind gusts.
- **Weather alerts (US):** active National Weather Service warnings, watches and advisories for your location, as coloured banners.
- **Nearby lightning (optional):** live strikes within a radius you choose, with distance and direction, from the [Blitzortung.org](https://www.blitzortung.org) volunteer network.
- **Your Tempest weather station (optional):** live readings from your own [Tempest](https://tempest.earth) station: temperature, wind every 3 seconds, rain, pressure, lightning and about 20 more, each switchable. Straight from the hub on your network, or through your Tempest account, which adds Tempest's hourly and daily forecast.
- **Calendar:** today's events from the calendars you pick, with the one happening now highlighted.
- **Looks:** any installed font, clock and text weight, text and background colours, background and whole-display opacity, a text outline (halo) for light text on light wallpaper, drop-shadow strength, size.

Requires macOS 15 (Sequoia) or later. Runs on Apple Silicon and Intel.

## Install

1. Download `SimpleDesktopWidget-<version>.dmg` from [Releases](../../releases) and open it.
2. Drag **SimpleDesktopWidget** to **Applications**.
3. Open it. The app is free and isn't notarised by Apple, so the first time macOS says it can't verify it. Click **Done**, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to SimpleDesktopWidget. Or, in Terminal, once:

   ```
   xattr -dr com.apple.quarantine /Applications/SimpleDesktopWidget.app
   ```

On first launch the settings window opens and macOS asks for calendar access. Set your location under **Weather** (search for a town, or use your current location), drag the widget where you want it and click **Done**.

The clock icon in the menu bar (or right-clicking the widget) has **Configure Widget…**, **Refresh Now** and **Quit**. **Start at login** is under General.

## Tempest weather station

Turn on **Show my Tempest station** in **Configure Widget…** and choose where the readings come from.

**Local hub** needs no account: the widget listens to what the hub broadcasts on your network (UDP port 50222), so the Mac has to be on the same network. Enter the station's elevation for sea-level pressure. Feels-like, dew point and similar values are calculated on your Mac. Daily rain, high and low, lightning counts and the pressure trend cover only the time the widget was running.

**Tempest account** adds the forecast, conditions and full daily totals. The widget signs in to your Tempest account with OAuth (authorization code with PKCE), so your password is only typed on tempestwx.com. Tempest wants each app registered, so once:

1. Sign in at [tempestwx.com/developers](https://tempestwx.com/developers/) and create an application with the callback URL `simpledesktopwidget://tempest`.
2. In **Configure Widget… → Tempest weather station**, choose **Tempest account** and paste the application's client ID. The client secret isn't needed.
3. Click **Sign In to Tempest…** and allow access.

Then pick the station, the readings to show, the wind and pressure units, live updates (over a WebSocket) or how often to check, and the forecast. The access token is kept in your login Keychain; **Sign Out** deletes it from this Mac. Because releases are signed ad hoc, macOS may ask for Keychain access after an update.

## Permissions

| Permission | Used for | Asked when |
| --- | --- | --- |
| Calendars | Today's events | First launch |
| Location | "Use my current location" | Only if you click it |
| Local Network | Readings from your Tempest hub | Only if you turn on the Tempest station with **Local hub** |
| Screen Recording | **Frosted glass**: a blurred copy of the wallpaper behind the widget, which also hides desktop icons under it. Only the system wallpaper layer is captured, never icons or windows. | Only if you turn it on |
| Automation (Finder) | **Move desktop icons out of the widget's way**: icons under the widget are moved to the nearest free spot. Needs Finder's desktop **Sort By** set to **None**. | Only if you turn it on |

Because the app is signed ad hoc, macOS may ask again for these after an update.

## Data sources

- Forecast: [Open-Meteo](https://open-meteo.com), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Checked every 30 minutes.
- Alerts: [National Weather Service](https://www.weather.gov/documentation/services-web-api) API, US only. Checked every 5 minutes.
- Lightning: [Blitzortung.org](https://www.blitzortung.org), a community network; its data is for private, non-commercial use. The widget receives the worldwide strike stream and filters it on your Mac, so your location isn't sent. Off by default. **Not for safety decisions.**

- Tempest: your own station's data, from its hub on your network or from the [Tempest API](https://apidocs.tempestwx.com) by WeatherFlow-Tempest, for personal use under its [data policy](https://weatherflow.github.io/Tempest/api/remote-developer-policy.html). Off by default.

Your location goes to Open-Meteo and the NWS only to fetch the forecast and alerts for it. Settings stay on your Mac (`defaults read com.kingsqueak.SimpleDesktopWidget`).

## Build

Swift package, AppKit + SwiftUI; Xcode command-line tools.

```
./build.sh            # build/SimpleDesktopWidget.app (universal)
./build.sh install    # also copies it to ~/Applications and restarts it
./build.sh dmg        # also makes build/SimpleDesktopWidget-<version>.dmg
```

The version is in `VERSION`. The icon is generated by `scripts/make-icon.py`, and the README screenshot by `scripts/make-screenshot.py` (it runs the app with `--snapshot`, which renders the widget with made-up sample data). Pushing a `v*` tag builds the DMG on GitHub Actions.

## License

GPL-3.0-or-later. © 2026 KC2RGW Chris. See [LICENSE](LICENSE).
