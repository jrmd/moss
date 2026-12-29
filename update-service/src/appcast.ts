/**
 * Sparkle 2 RSS 2.0 appcast XML generator.
 */

import type { ReleaseEntry } from "./schema.ts";

export function escapeXml(value: string): string {
  return value
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&apos;");
}

/**
 * Escapes any `]]>` sequence inside a CDATA section by splitting it across
 * adjacent CDATA blocks (`]]]]><![CDATA[>`).
 */
export function escapeCdata(value: string): string {
  return value.replaceAll("]]>", "]]]]><![CDATA[>");
}

export function toRfc2822(isoTimestamp: string): string {
  return new Date(isoTimestamp).toUTCString();
}

export function buildAppcastXml(
  releases: readonly ReleaseEntry[],
  options: { arch: string; publicBaseUrl: string },
): string {
  const baseUrl = options.publicBaseUrl.replace(/\/+$/, "");
  const channelLink =
    options.arch === "arm64"
      ? `${baseUrl}/appcast.xml`
      : `${baseUrl}/v1/appcast/macos/${options.arch}.xml`;

  const items = releases
    .filter((release) => !release.yanked && release.platform === "macos" && release.arch === options.arch)
    .slice()
    .sort((a, b) => b.build - a.build);

  const lines: string[] = [
    '<?xml version="1.0" encoding="utf-8"?>',
    '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">',
    "  <channel>",
    `    <title>Moss Updates (${escapeXml(options.arch)})</title>`,
    `    <link>${escapeXml(channelLink)}</link>`,
    "    <description>Software updates for Moss</description>",
    "    <language>en</language>",
  ];

  for (const release of items) {
    lines.push("    <item>");
    lines.push(`      <title>Version ${escapeXml(release.version)}</title>`);
    if (release.channel !== "stable") {
      lines.push(`      <sparkle:channel>${escapeXml(release.channel)}</sparkle:channel>`);
    }
    lines.push(`      <pubDate>${escapeXml(toRfc2822(release.publishedAt))}</pubDate>`);
    lines.push(`      <sparkle:version>${release.build}</sparkle:version>`);
    lines.push(
      `      <sparkle:shortVersionString>${escapeXml(release.version)}</sparkle:shortVersionString>`,
    );
    lines.push(
      `      <sparkle:minimumSystemVersion>${escapeXml(release.minOsVersion)}</sparkle:minimumSystemVersion>`,
    );
    lines.push(
      `      <sparkle:hardwareRequirements>${escapeXml(release.arch)}</sparkle:hardwareRequirements>`,
    );
    lines.push(`      <link>${escapeXml(release.url)}</link>`);
    lines.push(
      `      <description><![CDATA[${escapeCdata(release.releaseNotesHtml)}]]></description>`,
    );
    lines.push(
      `      <enclosure url="${escapeXml(release.url)}" length="${release.size}" type="application/octet-stream" sparkle:edSignature="${escapeXml(release.ed25519Signature)}"/>`,
    );

    const signedDeltas = release.deltaFrom?.filter((delta) => delta.ed25519Signature !== undefined) ?? [];
    if (signedDeltas.length > 0) {
      lines.push("      <sparkle:deltas>");
      for (const delta of signedDeltas) {
        lines.push(
          `        <enclosure url="${escapeXml(delta.url)}" sparkle:deltaFrom="${delta.fromBuild}" length="${delta.size}" type="application/octet-stream" sparkle:edSignature="${escapeXml(delta.ed25519Signature!)}"/>`,
        );
      }
      lines.push("      </sparkle:deltas>");
    }

    lines.push("    </item>");
  }

  lines.push("  </channel>");
  lines.push("</rss>");
  lines.push("");

  return lines.join("\n");
}
