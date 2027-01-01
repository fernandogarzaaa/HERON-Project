"""Save files that visitors send."""
import os

from flask import Flask, request

app = Flask(__name__)
UPLOADS = "/srv/uploads"
app.config["MAX_CONTENT_LENGTH"] = 5 * 1024 * 1024


@app.post("/upload")
def upload():
    sent = request.files["file"]
    path = os.path.join(UPLOADS, sent.filename)
    sent.save(path)
    return {"saved": sent.filename}
