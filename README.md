# Quiz night

An offline quiz for groups. One device hosts. Phones and laptops on the same Wi-Fi or hotspot join. No internet is needed while playing.

GitHub builds the apps for you: an Android app (APK) and a Windows app. You do not need to install anything on your own computer to build them.

Status: this code has not been compiled yet. The first GitHub build may fail on a small error. If it does, open the failed run, copy the red error text and send it back to get a fix.

## Part 1: Put the project on GitHub

1. Create a free account at github.com and sign in.
2. Click **New repository**. Name it `quiz-night`. Click **Create repository**.
3. On the new repository page, click **uploading an existing file**.
4. Open this project folder on your computer, select everything inside it (`lib`, `assets`, `docs`, `pubspec.yaml`, `README.md`, `.gitignore` and the `.github` folder) and drag it into the browser. Drag the contents, not the outer folder.
5. Click **Commit changes**.

If the hidden `.github` folder did not upload: click **Add file**, then **Create new file**. In the name box type `.github/workflows/build.yml` (the slashes create the folders). Paste in the full contents of `build.yml` from this project and click **Commit changes**.

## Part 2: Let GitHub build the apps

1. Click the **Actions** tab. A run called **Build apps** starts by itself after your upload. It takes about 10 to 15 minutes.
2. When the run shows a green tick, click it and scroll to **Artifacts** at the bottom.
3. Download **quiz-night-android** (contains `app-release.apk`) and **quiz-night-windows** (contains `quiz-night-windows.zip`). Unzip the downloads once to reach the files.
4. For a permanent download page: click **Releases**, then **Create a new release**, type a new tag such as `v1.0.0`, and publish. GitHub rebuilds and attaches the APK and the Windows zip to that release.

To build again after any change, edit a file on GitHub and commit, or go to **Actions**, **Build apps**, **Run workflow**.

## Part 3: Install

- **Android:** send `app-release.apk` to each phone (WhatsApp, Bluetooth, Nearby Share or USB). Open it and allow "install from this source".
- **Windows:** unzip `quiz-night-windows.zip` into a folder and run `quiz_night.exe`. Keep all the files in that folder together. Windows may warn that the app is from an unknown publisher: choose More info, then Run anyway.

## Part 4: Run a quiz

1. Pick one device as the host (a phone or a Windows laptop). Connect everyone to the same Wi-Fi or to the host phone's hotspot.
2. Host: open the app and tap **Host a quiz**. On Windows, if the firewall asks, allow **Private networks**.
3. Host: tap **Import questions** and choose your `.csv` or `.json` files. They appear in the host panel as new question sections, saved on the host device for next time.
4. Host panel: set group names and seconds per question, tick the sections, tap **Start quiz**.
5. Players on phones: open the app, tap **Join a quiz**, tap the quiz that appears (or type the address shown on the host screen).
6. Players on laptops: open a browser and type the address shown on the host screen, for example `http://192.168.1.5:3000`. No install needed.
7. Big screen: open the same address with `/board` on the end.

Rules: the first correct answer wins the point for that player's group. After answering, a player sees who has answered correctly so far.

## Team mode (for classes and tablets)

Pick **Team mode** under Game style in the host panel. The other style, Fastest finger, is still available.

Setup (host):
- Type the groups and their sizes, for example `Group A:4, Group B:4, Group C:10`. Leave off the number for no limit. Each group gets its own colour.
- Set seconds for the group's turn, seconds for the bonus round, and points per question (default 1).
- Choose the question sections and how many questions go on the board, then tap **Start quiz** once everyone has joined.

Players: each student joins on their own tablet, enters a name and picks a group (groups show how full they are, and a full group cannot be joined). Every screen has a coloured band with the group name and the student's name.

Each question:
1. The host picks a question number from the board (numbers are shuffled, so the number does not reveal the question) and which group is in turn. By default the turn rotates A, B, C and so on.
2. The question and options appear on every screen while the host reads it aloud.
3. The group in turn discusses. A member taps an option, then taps **Lock in answer**. The first lock-in is the group's answer. If correct, the group and the student who locked it in earn the full points.
4. If the answer is wrong or time runs out, a bonus round opens for the other groups, worth half points. The first group to lock in a correct answer wins the bonus, and the student who locked it in earns it.
5. The correct answer then shows on every screen, with what each group chose. The host taps **Choose next question**.

Scores show for groups and for individual students. The host screen also shows the correct answer, visible only on the host device, so the host can read along. The host can pass a question to the other groups early or end it early.

## Question files

**CSV (easiest, works from Excel or Google Sheets using Save as CSV).** One question per row: the question, then the options, then the correct answer as a letter (A to F) or number (1 to 6). See `docs/questions-template.csv`.

```
question,option A,option B,option C,option D,correct answer
"Which is the largest ocean?",Atlantic,Indian,Arctic,Pacific,D
```

**JSON**, if you prefer. `answer` counts from 0:

```json
{ "title": "Football", "questions": [
  { "q": "Question text?", "options": ["A", "B", "C", "D"], "answer": 2 }
] }
```

Players never receive the questions or answers early. Each question and its options are sent to phones only when the host starts that question.

## Limits

- iPhone is not built. It needs a Mac and an Apple developer setup.
- Imported question sections cannot be deleted from inside the app yet.
- Keep the host device awake and the app open for the whole quiz.
