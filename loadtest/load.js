// N users, each asking one question after another through the public door of the API, for a fixed time.
//   k6 run -e URL=https://api.flotilla.internal -e IP=<address> -e USERS=8 -e SECONDS=300 loadtest/load.js
// Questions come from questions.json ([{question, task_type, options}]), which is never committed.
import http from 'k6/http';
import { Counter, Trend } from 'k6/metrics';
import exec from 'k6/execution';

const C = __ENV.CERTS || '/certs';
const questions = JSON.parse(open(__ENV.QUESTIONS || './questions.json'));
const [ip, port] = (__ENV.IP || '127.0.0.1').split(':');
const URL = __ENV.URL || `https://api.flotilla.internal${port ? ':' + port : ''}`;

export const options = {
  scenarios: { users: { executor: 'constant-vus', vus: +(__ENV.USERS || 4), duration: `${__ENV.SECONDS || 60}s`, gracefulStop: '30m' } },
  hosts: { 'api.flotilla.internal': ip },
  tlsAuth: [{ cert: open(`${C}/tls.crt`), key: open(`${C}/tls.key`) }],
  insecureSkipTLSVerify: true,        // k6 cannot be given a private authority; ops/smoke.sh checks the server's name
  summaryTrendStats: ['avg', 'min', 'med', 'p(95)', 'p(99)', 'max', 'count'],
  noConnectionReuse: __ENV.NEW_CONNECTIONS === '1',
};

const seconds = new Trend('answer_seconds'), overhead = new Trend('network_ms', true);
const failed = new Counter('failed'), empty = new Counter('no_answer'), asked = new Counter('asked');
const tokens = new Counter('tokens_out'), second = new Counter('escalated');

export default function () {
  const q = questions[exec.scenario.iterationInTest % questions.length];
  const r = http.post(`${URL}/answer`, JSON.stringify(q), { headers: { 'Content-Type': 'application/json' }, timeout: '30m' });
  asked.add(1);
  if (r.status !== 200) { failed.add(1, { status: String(r.status) }); console.log(`failed: status ${r.status} ${r.error_code}`); return; }
  const d = r.json();
  seconds.add(d.seconds);
  overhead.add(r.timings.duration - d.seconds * 1000);   // the way from this client to the API and back
  tokens.add(d.tokens_out);
  if (!d.answer) empty.add(1);
  if (d.escalated) second.add(1);
}

export function handleSummary(d) {
  const m = d.metrics, v = (k, s) => (m[k] ? m[k].values[s] : 0);
  const t = d.state.testRunDurationMs / 1000;
  const out = {
    users: +(__ENV.USERS || 4), seconds: t, asked: v('asked', 'count'), failed: v('failed', 'count'),
    no_answer: v('no_answer', 'count'), escalated: v('escalated', 'count'), requests_per_second: v('asked', 'count') / t,
    tokens_per_second: v('tokens_out', 'count') / t,
    latency_s: Object.fromEntries(['avg', 'med', 'p(95)', 'p(99)', 'max'].map((s) => [s, v('http_req_duration', s) / 1000])),
    client_to_api_ms: { med: v('network_ms', 'med'), p95: v('network_ms', 'p(95)') },
  };
  return { stdout: `RESULT ${JSON.stringify(out)}\n` };
}
