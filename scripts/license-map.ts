export const brandPatterns = [
  /^app\/assets\/(icon|logo)\//,
  /^app\/android\/app\/src\/main\/res\/drawable[^/]*\/(android12splash|background|ic_launcher_foreground|splash)\.png$/,
  /^app\/android\/app\/src\/main\/res\/drawable[^/]*\/launch_background\.xml$/,
  /^app\/android\/app\/src\/main\/res\/mipmap-[^/]+\/ic_launcher\.png$/,
  /^app\/android\/app\/src\/main\/res\/mipmap-anydpi-v26\/ic_launcher\.xml$/,
  /^app\/(ios|macos)\/Runner\/Assets\.xcassets\/AppIcon\.appiconset\//,
  /^app\/ios\/Runner\/Assets\.xcassets\/(LaunchBackground|LaunchImage)\.imageset\//,
  /^app\/linux\/packaging\/antgrid\.png$/,
  /^app\/web\/(favicon\.png|icons\/)/,
  /^app\/windows\/runner\/resources\/app_icon\.ico$/,
  /^web\/public\/logo\/[^/]+\.(ico|png|svg)$/,
  /^web\/public\/og\/antgrid-card\.png$/,
];

export const thirdPartyPatterns = [
  /^packages\/auto_updater_macos\//,
  /^app\/assets\/fonts\//,
  /^packages\/carbon_flutter\/assets\//,
  /^packages\/carbon_flutter\/lib\/src\/foundations\/icons\.g\.dart$/,
  /^app\/\.prebuilt\//,
  /^app\/android\/gradle\/wrapper\//,
  /^app\/android\/gradlew(?:\.bat)?$/,
];

export function licenseForPath(path: string): string {
  if (brandPatterns.some((pattern) => pattern.test(path))) {
    return "LicenseRef-Antgrid-Brand";
  }
  if (path.startsWith("app/assets/fonts/") || path.startsWith("packages/carbon_flutter/assets/fonts/")) {
    return "OFL-1.1";
  }
  if (/^packages\/carbon_flutter\/(assets\/licenses\/|lib\/src\/foundations\/icons\.g\.dart$)/.test(path)) {
    return "Apache-2.0";
  }
  if (path.startsWith("app/.prebuilt/") || path.startsWith("packages/auto_updater_macos/")) return "MIT";
  if (/^app\/android\/(gradle\/wrapper\/|gradlew)/.test(path)) return "Apache-2.0";
  return "MPL-2.0";
}
