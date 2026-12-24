// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// This script runs in each page that rex-html loads. The viewer calls the
// functions of window.__rexhtml. All positions are in CSS pixels from the
// top left corner of the page.
(() => {
  const rh = (window.__rexhtml = { changes: 0, ranges: [], current: 0 });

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

  // The marks of the matches: one box for each line of each match, above
  // the page. The boxes are part of the document, so each snapshot holds
  // them. They take no clicks.
  const marks = document.createElement("div");
  marks.style.cssText = "position:absolute;left:0;top:0;width:0;height:0;pointer-events:none;z-index:2147483647";

  // Draw the marks again. The viewer calls this after each change of the
  // page layout, because the boxes do not move with the text.
  rh.mark = () => {
    const boxes = [];
    rh.ranges.forEach((range, index) => {
      const look = index === rh.current ? "background:rgba(255,120,0,.5);outline:2px solid #ff6a00" : "background:rgba(255,205,0,.4)";
      for (const rect of range.getClientRects()) {
        const box = document.createElement("div");
        box.style.cssText = `position:absolute;left:${rect.left + window.scrollX}px;top:${rect.top + window.scrollY}px;width:${rect.width}px;height:${rect.height}px;${look}`;
        boxes.push(box);
      }
    });
    marks.replaceChildren(...boxes);
    if (boxes.length && !marks.isConnected) document.documentElement.appendChild(marks);
    if (!boxes.length) marks.remove();
  };

  const position = (index) => {
    const range = rh.ranges[index];
    return range ? top(range.getBoundingClientRect()) : null;
  };

  // Find every place where the text occurs, without regard to case. A
  // match can cross element borders, for example "a <b>bold</b> word".
  // The first match at or below `from` becomes the current match. Returns
  // the number of matches, and the current match with its top edge.
  rh.find = (query, from) => {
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
    rh.current = Math.max(0, rh.ranges.findIndex((range) => top(range.getBoundingClientRect()) >= from));
    rh.mark();
    return { count: rh.ranges.length, index: rh.current, y: position(rh.current) };
  };

  // Make one match the current one and return its top edge.
  rh.show = (index) => {
    rh.current = index;
    rh.mark();
    return position(index);
  };

  // Count the changes that the page makes to itself, so that the viewer
  // can draw a page again after its scripts change it. The marks above
  // are not a change of the page.
  new MutationObserver((records) => {
    if (records.some((record) => record.target !== marks && !(record.target === document.documentElement && [...record.addedNodes, ...record.removedNodes].every((node) => node === marks)))) rh.changes += 1;
  }).observe(document.documentElement, { subtree: true, childList: true, attributes: true, characterData: true });
})();
