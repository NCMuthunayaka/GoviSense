# GoviSense

### Data-informed agricultural market intelligence for Sri Lanka

GoviSense helps farmers, agricultural officers, and planners make better crop
and market decisions before supply pressure becomes a price shock. It brings
together historical market data, weather signals, crop information, demand
estimates, and field feedback in one decision-support platform.

The platform is designed for a Sri Lankan pilot beginning in Anuradhapura,
with a focus on big onion and chilli. Its architecture is designed to expand
to additional crops and districts.

> **Project status:** GoviSense is an active pilot and research platform. The
> forecasts and recommendations are decision-support signals, not guarantees
> of future prices, yields, or farm income.

## Why GoviSense?

Agricultural markets can move quickly. A strong harvest can create a glut and
reduce farm-gate prices, while a production shortfall can increase consumer
prices. GoviSense turns these signals into an understandable workflow:

1. Forecast upcoming harvest supply and market prices.
2. Compare expected supply with estimated demand.
3. Highlight glut, balanced, or shortage pressure.
4. Explore scenarios and receive practical planning recommendations.
5. Capture field reports so future planning can learn from real outcomes.

## Core capabilities

### For farmers

- Personalised crop recommendations based on location, season, soil, and
  irrigation information.
- Expected price ranges, risk levels, water needs, and planting windows.
- Market-pressure guidance for the expected harvest period.
- Planting and harvest reporting with digital receipts.
- Localised farmer experience in English, Sinhala, and Tamil.
- Alerts for market conditions, deadlines, and important actions.
- Responsive web/PWA and Flutter mobile experiences for field use.

### For officers and planners

- Planning overview for supply, demand, prices, and market pressure.
- One-to-three-month wholesale and retail price outlooks.
- Gap and import timeline support for potential shortages.
- Interactive what-if simulation for area, yield, losses, and lead time.
- Decision history and adoption tracking.
- Data-source catalogue with freshness and provenance information.
- Evaluation scoreboard with model-versus-baseline comparisons.
- Confidence indicators and visible forecast assumptions.

## How the intelligence layer works

GoviSense combines four connected analytical capabilities:

| Capability | Purpose |
| --- | --- |
| Harvest volume forecasting | Estimates crop supply using historical production, planting lags, yield patterns, and weather signals. |
| Price forecasting | Projects wholesale and retail prices across multiple future horizons and shows the expected direction. |
| Supply Pressure Index (SPI) | Compares forecast supply with projected demand to classify glut, balanced, or shortage pressure. |
| Recommendation optimisation | Converts market gaps into practical options such as planting adjustments, storage buffers, and targeted imports. |

The headline indicator is:

```text
Supply Pressure Index = (Forecast Supply - Projected Demand) / Projected Demand
```

The dashboard presents this metric in plain language so that users can move
from a model result to an informed decision.

## Built for trustworthy decisions

- **Traceable outputs:** forecast responses carry run, data, model, and
  assumption metadata.
- **Data provenance:** the catalogue records source information and data
  freshness.
- **Uncertainty visibility:** forecasts can include prediction intervals and
  confidence indicators.
- **Baseline comparison:** models are evaluated against appropriate baselines
  rather than presented without context.
- **Feedback loop:** planting and harvest reports provide a path from
  prediction to observed field outcomes.
- **Role-aware workflows:** farmer, officer, and administrator experiences are
  separated by the application and API.

## Product architecture

```text
┌──────────────────────┐   ┌──────────────────────┐
│ React web/PWA         │   │ Flutter mobile app   │
│ Farmer + officer UX   │   │ Farmer + officer UX  │
└──────────┬───────────┘   └──────────┬───────────┘
           └──────────────┬───────────┘
                          │ REST API
                 ┌────────▼────────┐
                 │ FastAPI backend │
                 │ Auth + workflows│
                 └────────┬────────┘
                          │
                 ┌────────▼────────┐
                 │ Forecasting and │
                 │ optimisation    │
                 └────────┬────────┘
                          │
                 ┌────────▼────────┐
                 │ PostgreSQL /    │
                 │ research data   │
                 └─────────────────┘
```

### Technology stack

- **Backend:** Python, FastAPI, SQLAlchemy, PostgreSQL
- **Forecasting and optimisation:** LightGBM, SARIMAX, SciPy HiGHS
- **Web application:** React, TypeScript, Vite, Tailwind CSS
- **Mobile application:** Flutter and Dart
- **Quality:** Pytest, Ruff, frontend build checks, and continuous integration
- **Deployment:** Docker Compose for a reproducible local stack

## Data ecosystem

The data layer is designed to combine:

- Central Bank of Sri Lanka (CBSL) market price reports
- Hector Kobbekaduwa Agrarian Research and Training Institute (HARTI)
  bulletins
- Department of Census and Statistics (DCS) agricultural and consumption data
- Open-Meteo historical weather data
- WFP Humanitarian Data Exchange food-price data
- Farmer planting and harvest feedback

## Quick start

### Prerequisites

- Python 3.10 or newer
- Node.js 20 or newer
- PostgreSQL 14 or newer, or Docker Desktop
- Flutter SDK for mobile development

### Backend and data pipeline

From the repository root:

```powershell
python -m venv .venv
.venv\Scripts\activate
python -m pip install -r requirements.txt
Copy-Item .env.example .env
python scripts\seed_demo.py
python scripts\run_pipeline.py
```

Start the API locally:

```powershell
uvicorn --app-dir src govisense.api.main:app --reload --host 0.0.0.0 --port 8000
```

The backend loads `DATABASE_URL` from the repository-root `.env` for this
direct local run. Use a local PostgreSQL URL here. For Railway, configure
`DATABASE_URL` as a Railway service variable pointing to Neon; do not deploy or
commit the local `.env`. Docker Compose uses its own `db` service URL.

The interactive API documentation is available at
`http://localhost:8000/docs` while the server is running.

Tests create and drop temporary `govisense_test_*` databases. Set
`TEST_DATABASE_URL` to local PostgreSQL before running them. The test fixture
rejects remote database hosts, including Neon, to protect live data.

### Web dashboard

```powershell
npm --prefix frontend install
npm --prefix frontend run dev
```

The Vite development server proxies API requests to the local backend. The
dashboard supports officer, administrator, and farmer views.

New officer registrations remain pending until an administrator approves them.
After approval, the API emails a one-time verification code to the contact
email used as the officer's username at registration; the officer must verify
that code before signing in. Farmers sign up with one username/email field and
do not need email verification. Password-reset codes are emailed and expire
after five minutes. A reset email is sent to the registered email address,
and each reset code can only be used once. Officer registration codes are also
emailed to the officer's registered contact address.

Officer email verification uses the same email entered as the account username;
no separate contact-email field or database migration is needed. The existing
`user_security_state.officer_email` column stores it for approval and code
verification.

Configure `RESEND_API_KEY` and `EMAIL_FROM` in local `.env` and as Railway
service variables to send account emails through Resend. The sender domain
must be verified in Resend. When `RESEND_API_KEY` is set, the backend uses
Resend and reports delivery errors instead of silently falling back to SMTP.
If Resend is not configured, the backend supports SMTP using `SMTP_HOST`,
`SMTP_PORT`, `SMTP_FROM`, and optional `SMTP_USERNAME` / `SMTP_PASSWORD`.
For Amazon SES SMTP, use `email-smtp.<region>.amazonaws.com` and SES-generated
SMTP credentials (not AWS access keys). SES sandbox accounts can only send to
verified recipients; request production access for general delivery. For an
SSL-only SMTP provider, set `SMTP_USE_SSL=true` and `SMTP_USE_TLS=false`.

### Docker Compose

To run the database, backend, and web application together:

```powershell
docker compose up --build
```

The web application is then available at `http://localhost:3000` and the API
at `http://localhost:8000`.

### Flutter mobile app

For Chrome, use the fixed browser port allowed by the backend CORS policy:

```powershell
cd mobile
flutter pub get
flutter run -d chrome --web-hostname=localhost --web-port=5000
```

Alternatively, run `run_farmer_app_chrome.bat` from the repository root.
The app uses the deployed backend by default. Plain `flutter run` in Chrome
chooses a random port, which the deployed backend may reject with a browser
connection error. Stop the old Flutter session before relaunching on port 5000.
To test local backend changes, start the API on port 8000 and append
`--dart-define=API_ENV=local` to the Chrome command.
Or, from the repository root, run `run_farmer_app_chrome.bat local` to start
the updated local backend and then the app together. The local backend uses
the existing configured PostgreSQL database; no second database is created.

For an Android emulator with the local backend running on port 8000:

```powershell
cd mobile
flutter pub get
flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8000
```

For a physical device, replace the API URL with a backend address reachable
from that device. To create a release APK:

```powershell
flutter build apk --release
```

## Validation

Run the backend tests from the repository root:

```powershell
python -m pytest tests/
```

Run the frontend tests and production build:

```powershell
npm --prefix frontend test
npm --prefix frontend run build
```

## Repository guide

| Directory | Contents |
| --- | --- |
| [`src/govisense/`](src/govisense/) | Backend API, data, models, evaluation, and feedback modules |
| [`frontend/`](frontend/) | React web/PWA application |
| [`mobile/`](mobile/) | Flutter mobile application |
| [`scripts/`](scripts/) | Data preparation, pipeline, evaluation, and utility commands |
| [`tests/`](tests/) | Backend and contract test suites |
| [`docs/`](docs/) | API contracts, model documentation, validation notes, and project references |

For the API contract and response metadata, see
[`docs/api_contract.md`](docs/api_contract.md). For model evaluation context,
see [`docs/model_evaluation_scoreboard.md`](docs/model_evaluation_scoreboard.md).

## Responsible use

GoviSense is intended to support—not replace—local agronomic knowledge,
official guidance, and human judgement. Users should consider local weather,
soil conditions, input costs, market access, and other information before
acting on a forecast or recommendation.

## Contributing

Contributions that improve data quality, model evaluation, accessibility,
localisation, and field usability are welcome. Please open an issue to
discuss a substantial change before submitting a pull request.

## License

No public license has been declared yet. Please contact the maintainers before
redistributing or using the project outside its intended pilot context.
