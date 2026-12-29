# Sonora reviewer

Posts a finished review on a pull request as `sonora-reviewer[bot]`, so that automated reviews do
not appear under a person's name. It can comment or approve. It does not write reviews, edit pull
requests, merge or push. It runs on the
project owner's Mac, and CI does not use it.

## Use

Run the installed copy, never the one in the branch under review: that branch could change the script
and read the key.

```sh
P=~/.config/sonora-reviewer/post_review.py
python3 -I $P 12 review.md --commit SHA --reviewer Codex            # print it
python3 -I $P 12 review.md --commit SHA --reviewer Codex --publish  # post it as a comment
```

Note the full commit SHA when the review starts, and pass that one. The script refuses if the pull
request is closed, does not target `main` or has a different head commit. It cannot tell whether the
text really reviews that commit.

Add `--approve` to approve instead of only commenting. The review must end with these two lines, and
must not use the word "blocking" anywhere else:

```text
No blocking findings.
READY
```

The script also refuses a few contradictory phrases, but it does not understand the text. Whoever
publishes must read it first. An approval by the bot is not permission to merge: the project owner
decides that.

Read the printed text before publishing. The script refuses text with home folder paths, email
addresses, keys or tokens, but it cannot recognize everything private.

## Set up

Only the project owner does this, once.

1. Open [New GitHub App](https://github.com/settings/apps/new) in the personal account that owns
   the repository, not in an organization.
2. Fill in only this:
   - **Name:** `sonora-reviewer`, or a similar name if it is taken.
   - **Homepage URL:** the repository URL.
   - **Webhook:** clear **Active**.
   - **Repository permissions:** Pull requests, **Read and write**. Leave the rest without access.
     GitHub adds read access to metadata.
   - **Where can this app be installed:** Only on this account.
3. Create the app, and note its **App ID**.
4. Under **Private keys**, generate a key. The browser downloads a `.pem` file.
5. Under **Install App**, choose **Only select repositories** and select only `sonora-eq`.
6. Store both values outside the repository:

   ```sh
   mkdir -p -m 700 ~/.config/sonora-reviewer
   mv ~/Downloads/NAME.private-key.pem ~/.config/sonora-reviewer/private-key.pem
   chmod 600 ~/.config/sonora-reviewer/private-key.pem
   echo APP_ID > ~/.config/sonora-reviewer/app-id
   ```

7. Install the script from `main`. Repeat this after a reviewed change to it is merged:

   ```sh
   git fetch origin
   git show origin/main:Tools/sonora-reviewer/post_review.py > ~/.config/sonora-reviewer/post_review.py
   ```

Never commit the key or paste it into a chat. If it leaks, delete it on the app's page and generate
another.

GitHub has no separate permission for reviews: writing pull requests also allows editing them. The
script has no code to edit them, but anyone with the key could. The app cannot push or merge, because it has no access to contents.

## Test

```sh
python3 -m unittest discover Tools/sonora-reviewer
```
