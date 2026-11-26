// users 테이블의 name 컬럼을 full_name 으로 바꾸는 과정을 재현하는 앱
// 이미지는 하나, APP_MODE 로 버전별 동작을 바꾼다
//   v1 : name 만 읽고 쓴다                          (스키마 V1 필요)
//   v2 : name, full_name 둘 다 쓰고 full_name 우선 읽는다 (스키마 V2 이상, V4 이전)
//   v3 : full_name 만 읽고 쓴다                      (스키마 V3 이상)
const http = require('http');
const { Pool } = require('pg');

const MODE = process.env.APP_MODE || 'v1';
const pool = new Pool(); // PGHOST, PGUSER, PGPASSWORD, PGDATABASE 환경변수를 읽는다

const queries = {
  v1: {
    insert: (n) => pool.query('INSERT INTO users (name) VALUES ($1)', [n]),
    list: () => pool.query('SELECT id, name AS full_name FROM users ORDER BY id DESC LIMIT 3'),
  },
  v2: {
    // dual write : v1 pod 가 아직 name 을 읽으므로 두 컬럼에 모두 쓴다
    insert: (n) => pool.query('INSERT INTO users (name, full_name) VALUES ($1, $1)', [n]),
    // 백필 전 데이터는 full_name 이 비어 있을 수 있다
    list: () => pool.query('SELECT id, COALESCE(full_name, name) AS full_name FROM users ORDER BY id DESC LIMIT 3'),
  },
  v3: {
    insert: (n) => pool.query('INSERT INTO users (full_name) VALUES ($1)', [n]),
    list: () => pool.query('SELECT id, full_name FROM users ORDER BY id DESC LIMIT 3'),
  },
};

function send(res, code, body) {
  res.writeHead(code, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(body) + '\n');
}

async function handler(req, res) {
  const q = queries[MODE];
  try {
    if (req.url === '/health') return send(res, 200, { ok: true });
    if (req.url.startsWith('/users') && req.method === 'POST') {
      const name = new URL(req.url, 'http://x').searchParams.get('name') || 'anonymous';
      await q.insert(name);
      return send(res, 201, { mode: MODE, created: name });
    }
    if (req.url.startsWith('/users')) {
      const { rows } = await q.list();
      return send(res, 200, { mode: MODE, users: rows });
    }
    return send(res, 404, { error: 'not found' });
  } catch (err) {
    // 스키마와 앱 버전이 안 맞으면 여기로 온다 (column "name" does not exist 등)
    console.error(`[${MODE}] ${err.message}`);
    return send(res, 500, { mode: MODE, error: err.message });
  }
}

const server = http.createServer(handler).listen(3000, () => console.log(`listening on 3000 (mode=${MODE})`));

// node 가 PID 1 이면 SIGTERM 을 기본으로 무시한다
// → 처리하지 않으면 pod 가 terminationGracePeriodSeconds(30초) 동안 옛 버전 그대로 살아 있다
process.on('SIGTERM', () => {
  console.log('SIGTERM : 새 요청을 받지 않고 종료');
  server.close(() => pool.end().then(() => process.exit(0)));
});
