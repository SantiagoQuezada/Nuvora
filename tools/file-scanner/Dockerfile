FROM python:3.12-slim
WORKDIR /scanner
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY scanner.py .
USER 65532:65532
CMD ["python", "-B", "scanner.py"]
