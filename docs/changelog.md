---
layout: default
title: Changelog
description: What changed in each scuttle release.
permalink: /changelog/
nav: site
---

# Changelog

{% capture changelog %}{% include changelog.md %}{% endcapture %}
{{ changelog | markdownify }}
