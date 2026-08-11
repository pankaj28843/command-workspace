#!/bin/sh
set -eu
cdp --browser-mode headed workflow web-research extract --url-file research/aria2/pages/failed-urls.txt --out-dir research/aria2/pages --max-pages 100 --parallel 1 --wait 30s --settle 3s --wait-until useful-content --selector body --content-extractor auto --min-visible-words 5 --min-markdown-words 5 --min-html-chars 64 --json
