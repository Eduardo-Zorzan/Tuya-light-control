# Personal Mood Model Training (`tools/mood-model`)

Train a personal Core ML mood head (`MoodHead.mlpackage`) from moments you marked in catLight's tuning window.

## 1. Setup

Use Python 3.12 with a virtual environment:

```bash
cd tools/mood-model
python3.12 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
```

## 2. Export examples from catLight

1. Turn on **Modo Música** in catLight.
2. Click **Ajustar** on the Modo Música card to open the tuning window.
3. While music plays, click the mood pad to mark moments (aim for 150–300 marks across 10–20+ songs).
4. Click **Exportar** and save `mood-examples.jsonl`.

## 3. Train and read the CV report

```bash
python3 train.py /path/to/mood-examples.jsonl --out MoodHead.mlpackage
```

`train.py` prints:
- **Built-in MAE**: average absolute error of catLight's built-in mood formulas on your labels.
- **5-fold CV MAE**: cross-validated error of your trained personal head. Lower is better; if CV MAE is lower than Built-in MAE, your personal model matches your taste better.

To generate a tiny deterministic fixture head for unit tests:

```bash
python3 train.py --fixture --out MoodHeadFixture.mlpackage
```

## 4. Import into catLight

1. Open the **Ajustar** window in catLight.
2. Click **Importar modelo…** and select `MoodHead.mlpackage`.
3. Switch the mood source picker from **Integrado** to **Meu modelo**.
4. Mark at least 20 new moments after importing to see the held-out comparison error in the window.
