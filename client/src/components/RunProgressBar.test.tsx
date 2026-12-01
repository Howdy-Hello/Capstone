import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import RunProgressBar from "./RunProgressBar";

function renderBar(maxDay: number | null, day = 15) {
  const container = document.createElement("div");
  container.innerHTML = renderToStaticMarkup(<RunProgressBar day={day} maxDay={maxDay} height={5} color="#7C3AED" />);
  return container;
}

test("an endless run shows a still bar, not a looping loading bar", () => {
  const view = renderBar(null);
  expect(view.querySelector('[role="progressbar"]')).toBeNull();
  expect(view.innerHTML).not.toContain("MuiLinearProgress-indeterminate");
  expect(view.firstElementChild?.getAttribute("aria-hidden")).toBe("true");
});

test("a 30-day run reports how far through it the player is", () => {
  const progress = renderBar(30).querySelector('[role="progressbar"]');
  expect(progress?.getAttribute("aria-valuenow")).toBe("50");
  expect(progress?.getAttribute("aria-label")).toBe("Run progress");
  expect(renderBar(30, 31).querySelector('[role="progressbar"]')?.getAttribute("aria-valuenow")).toBe("100");
});
