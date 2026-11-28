import subprocess

print("Initializing git and updating remote...")
subprocess.run(["git", "init"])
subprocess.run(["git", "branch", "-M", "main"])
subprocess.run(["git", "remote", "remove", "origin"], stderr=subprocess.DEVNULL)
subprocess.run(["git", "remote", "add", "origin", "https://github.com/jason8105/vexture-clone-duplika.git"])
subprocess.run(["git", "add", "."])
subprocess.run(["git", "commit", "-m", "feat: uploading super bear"])
subprocess.run(["git", "push", "-u", "origin", "main", "--force"])

print("Git operations completed successfully!")
