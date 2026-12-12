# Farm setup and recommendation readiness

Home and Compare show Farm setup before any crop recommendations when setup
is incomplete. The Profile tab also contains it for later edits. The pH input
is visible initially; the farmer must enter a measurement or explicitly choose
“I do not know”. No recommendation request is sent before setup is complete.
Farmers confirm district, land size, planting month, water source and water
reliability. Soil type and measured pH are optional; unknown pH is stored as NULL.
Old profiles require confirmation because their stored values may have come
from earlier client defaults. Legacy pH and water values are not prefilled in
the confirmation form.

The mobile app loads the saved profile before requesting advice, discards stale
recommendation responses, and refreshes after a successful profile save. A failed
save leaves the prior profile intact and shows a retry message.
The app also rejects recommendation responses without setup-readiness metadata
and profile-save responses that fail to confirm the new fields. Updating the
database alone does not update a deployed backend. Use
`run_farmer_app_chrome.bat local` to run this workspace's backend and mobile app
together, or deploy the backend changes before using the deployed API.

`GET /api/farmer/top3` requires explicit district, positive land area, planting
month, water source (`rainfall`, `canal_tank`, `well`, `other`), water reliability
(`reliable`, `limited`, `uncertain`) and `conditions_confirmed=true` before scoring.
Incomplete requests return `setup_required=true`, an empty `top3`, missing inputs
and a separate general crop catalogue. This gate applies to every client.

Complete setup with missing agronomic evidence returns `preliminary`, low
confidence and an explanation of unverified factors. Missing scoring terms are
excluded and remaining weights redistributed. With no measurable factors the
score is unavailable, allocations remain zero and the app says “Fit not assessed.”
Personalised classification additionally requires supplied pH, rainfall, seasonal
water quantity, temperature, zone and reported reliable water. “Personalised”
does not mean independently verified or guaranteed.

No weather provider or soil sensor was added. The mobile setup therefore normally
produces preliminary advice. Rainfall, temperature and zone are no longer silently
assigned regional constants. If annual rainfall is explicitly supplied without
seasonal water quantity, the scorer discloses its existing 65% seasonal estimate;
the recommendation remains preliminary.

Database: `data/database/migrations/20261212_farmer_conditions.sql` adds the nullable
JSONB `farmer_profiles.farm_conditions` column, without altering existing records.
It runs through the application's existing startup migration runner. Both schema
files include it for new databases. Restart the backend when deploying this change.

The web API helper also omits unknown values; older web requests without confirmed
setup receive the same setup-required response. The interactive setup form is in
the mobile app.
