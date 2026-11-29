import {
  Bar,
  BarChart,
  Line,
  LineChart,
  ResponsiveContainer,
  Tooltip,
  XAxis,
  YAxis
} from 'recharts';

const formatChartValue = value => {
  const number = Number(value);
  return Number.isFinite(number)
    ? number.toLocaleString(undefined, { maximumFractionDigits: 4 })
    : value;
};

const chartTooltipFormatter = (value, name) => [formatChartValue(value), name];

export default function ResearchCharts({ variant, data }) {
  if (variant === 'growth') {
    return (
      <ResponsiveContainer width="100%" height={260}>
        <BarChart data={data} margin={{ top: 8, right: 12, bottom: 4, left: 0 }}>
          <XAxis dataKey="metric" />
          <YAxis tickFormatter={formatChartValue} width={64} />
          <Tooltip formatter={chartTooltipFormatter} />
          <Bar dataKey="value" name="Value" />
        </BarChart>
      </ResponsiveContainer>
    );
  }

  const isRevenueProfit = variant === 'revenue-profit';
  const firstKey = isRevenueProfit ? 'revenue' : 'eps';
  const secondKey = isRevenueProfit ? 'netProfit' : 'freeCashFlow';
  const firstName = isRevenueProfit ? 'Revenue' : 'EPS';
  const secondName = isRevenueProfit ? 'Net Profit' : 'Free Cash Flow';

  return (
    <ResponsiveContainer width="100%" height={280}>
      <LineChart data={data} margin={{ top: 8, right: 12, bottom: 4, left: 0 }}>
        <XAxis dataKey="year" />
        <YAxis tickFormatter={formatChartValue} width={64} />
        <Tooltip formatter={chartTooltipFormatter} />
        <Line type="monotone" dataKey={firstKey} name={firstName} dot />
        <Line type="monotone" dataKey={secondKey} name={secondName} dot />
      </LineChart>
    </ResponsiveContainer>
  );
}
