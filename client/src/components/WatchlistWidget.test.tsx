import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { Line, LineChart } from "recharts";
import { getStockHistoryBySymbol, mockStockCompanies, Stock } from "../data/mockStocks";
import { D } from "../theme/design";
import WatchlistWidget, { WATCHLIST_DAYS, watchlistTrend } from "./WatchlistWidget";

jest.mock("react-router-dom", () => {
  const React = require("react");
  return { Link: React.forwardRef(({ to, children, ...props }: any, ref: any) => <a ref={ref} href={to} {...props}>{children}</a>) };
}, { virtual: true });

jest.mock("recharts", () => ({
  ResponsiveContainer: ({ children }: any) => children,
  LineChart: jest.fn(({ children }: any) => children),
  YAxis: () => null,
  Line: jest.fn(() => null),
}));

beforeEach(() => {
  (LineChart as unknown as jest.Mock).mockImplementation(({ children }: any) => children);
});

const flatStock: Stock = {
  ...mockStockCompanies[0], currentPrice: 100, previousPrice: 100,
  dayChange: 0, dayChangePercent: 0, volume: 0, eventImpact: 0,
};

test.each([
  [D.green, "+10.00%", [100, 110]],
  [D.red, "-10.00%", [100, 90]],
  [D.t3, "0.00%", [100, 100]],
])("the watchlist line is %s and shows %s when the chart moves %j", (color, label, closes) => {
  // A falling day must not paint a rising 7-day chart red (or vice versa).
  const stock: Stock = { ...flatStock, dayChangePercent: closes[1] > closes[0] ? -3 : 3 };
  const history = getStockHistoryBySymbol(stock.symbol, 2).map((price, i) => ({ ...price, closePrice: closes[i] }));
  (Line as unknown as jest.Mock).mockClear();

  const view = renderToStaticMarkup(<WatchlistWidget stocks={[stock]} getHistory={() => history} />);

  expect((Line as unknown as jest.Mock).mock.calls[0][0].stroke).toBe(color);
  expect(view).toContain(label);
  expect(view).toContain(`${WATCHLIST_DAYS}D`);
});

test("the percentage measures the same 7 days the chart draws", () => {
  const history = getStockHistoryBySymbol(flatStock.symbol, 30);
  const { data, changePercent } = watchlistTrend(flatStock, history);
  const first = history[history.length - 1 - WATCHLIST_DAYS].closePrice;
  const last = history[history.length - 1].closePrice;

  expect(data).toEqual(history.slice(-(WATCHLIST_DAYS + 1)));
  expect(changePercent).toBeCloseTo(((last - first) / first) * 100);
});

test("a single close falls back to the daily change", () => {
  const history = getStockHistoryBySymbol(flatStock.symbol, 1);
  expect(watchlistTrend({ ...flatStock, dayChangePercent: 1.5 }, history).changePercent).toBe(1.5);
});

test.each([1, 8, 60])("watchlist graphs show at most the latest 8 closes of a %s-day history", (days) => {
  const history = getStockHistoryBySymbol(flatStock.symbol, days);
  (LineChart as unknown as jest.Mock).mockClear();

  renderToStaticMarkup(<WatchlistWidget stocks={[flatStock]} getHistory={() => history} />);

  expect((LineChart as unknown as jest.Mock).mock.calls[0][0].data).toEqual(history.slice(-(WATCHLIST_DAYS + 1)));
});

test("a long history labels the chart with its 7-day range", () => {
  const history = getStockHistoryBySymbol(flatStock.symbol, 60);
  const view = renderToStaticMarkup(<WatchlistWidget stocks={[flatStock]} getHistory={() => history} />);
  expect(view).toContain("Day 53 to Day 60");
});
