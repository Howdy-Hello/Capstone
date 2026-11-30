import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { Line, LineChart } from "recharts";
import { getStockHistoryBySymbol, mockStockCompanies, Stock } from "../data/mockStocks";
import { D } from "../theme/design";
import WatchlistWidget from "./WatchlistWidget";

jest.mock("react-router-dom", () => {
  const React = require("react");
  return { Link: React.forwardRef(({ to, ...props }: any, ref: any) => <a ref={ref} href={to} {...props} />) };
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

test.each([
  [2, D.green, [100, 90]],
  [-2, D.red, [90, 100]],
  [0, D.t3, [90, 100]],
  [-0.001, D.t3, [100, 90]],
])("a %s%% daily change colors the watchlist line independently of its history", (dayChangePercent, color, closes) => {
  const stock: Stock = {
    ...mockStockCompanies[0], currentPrice: 100, previousPrice: 100,
    dayChange: 0, dayChangePercent, volume: 0, eventImpact: 0,
  };
  const history = getStockHistoryBySymbol(stock.symbol, 2).map((price, i) => ({ ...price, closePrice: closes[i] }));
  (Line as unknown as jest.Mock).mockClear();

  renderToStaticMarkup(<WatchlistWidget stocks={[stock]} getHistory={() => history} />);

  expect((Line as unknown as jest.Mock).mock.calls[0][0].stroke).toBe(color);
});

test.each([1, 8, 15, 60])("watchlist graphs show at most the latest 15 days of a %s-day history", (days) => {
  const stock: Stock = {
    ...mockStockCompanies[0], currentPrice: 100, previousPrice: 100,
    dayChange: 0, dayChangePercent: 0, volume: 0, eventImpact: 0,
  };
  const history = getStockHistoryBySymbol(stock.symbol, days);
  (LineChart as unknown as jest.Mock).mockClear();

  const markup = renderToStaticMarkup(<WatchlistWidget stocks={[stock]} getHistory={() => history} />);

  expect((LineChart as unknown as jest.Mock).mock.calls[0][0].data).toEqual(history.slice(-15));
  if (days > 15) expect(markup).toContain(`Day ${days - 14} to Day ${days}`);
});
