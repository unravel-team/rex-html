// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// This script runs in each page that rex-html loads. The viewer calls the
// functions of window.__rexhtml. All positions are in CSS pixels from the
// top left corner of the page.
(() => {
  const rh = (window.__rexhtml = { changes: 0, ranges: [] });

  rh.height = () => Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0);

  rh.text = () => ({ title: document.title, text: document.body ? document.body.innerText : "" });

  const top = (rect) => rect.top + window.scrollY;

  rh.anchor = (name) => {
    const target = document.getElementById(name) || document.getElementsByName(name)[0];
    return target ? top(target.getBoundingClientRect()) : null;
  };

  // What is at a point: a link inside the page, a link to a local file, a
  // link to another place, or something else. A click on something else
  // goes to the page, so that its own scripts can react.
  rh.click = (x, y) => {
    const element = document.elementFromPoint(x - window.scrollX, y - window.scrollY);
    if (!element) return { kind: "none" };
    const link = element.closest("a[href]");
    if (!link) {
      element.click();
      return { kind: "none" };
    }
    const url = new URL(link.href, document.baseURI);
    const here = new URL(document.baseURI);
    const fragment = decodeURIComponent(url.hash.slice(1));
    if (url.protocol === here.protocol && url.host === here.host && url.pathname === here.pathname && url.search === here.search) {
      const position = fragment ? rh.anchor(fragment) : 0;
      return position === null ? { kind: "none" } : { kind: "anchor", y: position };
    }
    if (url.protocol === "file:") return { kind: "file", path: decodeURIComponent(url.pathname), fragment };
    return { kind: "url", url: url.href };
  };

  const highlight = (name, ranges) => {
    if (!window.CSS || !CSS.highlights) return;
    if (ranges.length) CSS.highlights.set(name, new Highlight(...ranges));
    else CSS.highlights.delete(name);
  };

  // Find every place where the text occurs, without regard to case. A
  // match can cross element borders, for example "a <b>bold</b> word".
  rh.find = (query) => {
    rh.ranges = [];
    const needle = query.toLowerCase();
    if (needle && document.body) {
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
        acceptNode: (node) => {
          const parent = node.parentElement;
          if (!parent || parent.closest("script, style, noscript")) return NodeFilter.FILTER_REJECT;
          return parent.getClientRects().length ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
        },
      });
      const nodes = [];
      let all = "";
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        nodes.push({ node, start: all.length });
        all += node.data.toLowerCase();
      }
      const locate = (offset, last) => {
        // Binary search for the text node that holds this offset.
        let low = 0;
        let high = nodes.length - 1;
        while (low < high) {
          const middle = (low + high + 1) >> 1;
          if (nodes[middle].start <= offset - (last ? 1 : 0)) low = middle;
          else high = middle - 1;
        }
        return [nodes[low].node, offset - nodes[low].start];
      };
      for (let at = all.indexOf(needle); at !== -1; at = all.indexOf(needle, at + needle.length)) {
        const range = document.createRange();
        range.setStart(...locate(at, false));
        range.setEnd(...locate(at + needle.length, true));
        rh.ranges.push(range);
      }
    }
    highlight("rexhtml-find", rh.ranges);
    highlight("rexhtml-current", []);
    return rh.ranges.length;
  };

  // Mark one match as the current one and return its top edge.
  rh.show = (index) => {
    const range = rh.ranges[index];
    if (!range) return null;
    highlight("rexhtml-current", [range]);
    return top(range.getBoundingClientRect());
  };

  const style = document.createElement("style");
  style.textContent =
    "::highlight(rexhtml-find){background-color:#ffe066;color:#000}" +
    "::highlight(rexhtml-current){background-color:#ff8c1a;color:#000}";
  document.documentElement.appendChild(style);

  // Count the changes that the page makes to itself, so that the viewer
  // can draw a page again after its scripts change it. The observer starts
  // last, so it does not count the style element above.
  new MutationObserver(() => {
    rh.changes += 1;
  }).observe(document.documentElement, { subtree: true, childList: true, attributes: true, characterData: true });
})();
