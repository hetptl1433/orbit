# Orbit

Orbit is a SwiftUI personal assistant for iPhone and iPad. It brings tasks, reminders, calendars, email, job tracking, finance, and health into one app.

## What Orbit does

- Run offline typed chat on a supported device using Qwen3 and MLX. Choose a local model based on the device's memory and performance.
- Manage To Dos and reminders from the app, Home Screen widgets, Siri shortcuts, or Apple Watch.
- Bring Gmail and Outlook mail together with Apple, Google, and Outlook calendars.
- Review AI-suggested job updates before applying them to the tracker.
- Use optional OpenAI-powered chat and live voice.

## Build the iOS app

Open `ios/JobRadar/JobRadar.xcodeproj` in Xcode and select the `JobRadar` scheme. The [iOS setup guide](ios/JobRadar/README.md) covers prerequisites, XcodeGen, app integrations, and on-device model setup. Local MLX inference requires a physical device.

## Websites

The Orbit web preview demonstrates Home, Tasks, Jobs, Finance, Health, and More with sample data. Try it locally from the repository root:

```sh
npm run build
python3 -m http.server 4173 --directory dist
```

Open [the local preview](http://127.0.0.1:4173/). The Vercel configuration publishes the built preview and privacy policy from `dist/`.

The [legacy Job Radar website](https://hetptl1433.github.io/orbit/) is hosted from the [`legacy-job-dashboard` branch](https://github.com/hetptl1433/orbit/tree/legacy-job-dashboard).
