import urllib.request
import json
from datetime import datetime, timezone

GITHUB_TOKEN = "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"
REPO = "jason8105/Blurrmodz-virtual-gms"

headers = {
    "Authorization": f"token {GITHUB_TOKEN}",
    "Accept": "application/vnd.github+json",
    "User-Agent": "TermuxScript"
}

# Target date: September 20, 2026 (Is tareekh ya isse purane saare delete honge)
target_date = datetime(2026, 9, 20, 23, 59, 59, tzinfo=timezone.utc)

url = f"https://api.github.com/repos/{REPO}/actions/artifacts"
req = urllib.request.Request(url, headers=headers)

try:
    with urllib.request.urlopen(req) as response:
        data = json.loads(response.read().decode())
        artifacts = data.get("artifacts", [])
        
        deleted_count = 0
        for art in artifacts:
            art_id = art["id"]
            created_at_str = art["created_at"]
            
            art_date = datetime.fromisoformat(created_at_str.replace("Z", "+00:00"))
            
            if art_date <= target_date:
                print(f"Deleting artifact ID {art_id} created at {created_at_str}...")
                del_url = f"https://api.github.com/repos/{REPO}/actions/artifacts/{art_id}"
                del_req = urllib.request.Request(del_url, headers=headers, method="DELETE")
                try:
                    urllib.request.urlopen(del_req)
                    deleted_count += 1
                except Exception as del_err:
                    print(f"Failed to delete ID {art_id}: {del_err}")
            else:
                print(f"Skipping newer artifact ID {art_id} (created at {created_at_str})")

        print(f"Cleanup completed! Total artifacts deleted: {deleted_count}")
except Exception as e:
    print(f"Error fetching artifacts: {e}")
    